*&---------------------------------------------------------------------*
*& Report Z_ROLE_03C_UPDATE_ACTIVITY
*&---------------------------------------------------------------------*
*& Purpose: Batch Update Authorization Activity Fields for PFCG Roles
*& Description:
*&   Reads a CSV (.csv) file containing Activity field values for roles
*&   (Role Name, Field, Value-Low, Value-High), typically generated as
*&   <stem>_03c_Activity_converted.csv.
*&
*&   Logic:
*&   - Scans all authorization objects and authorizations (AUTH) in each
*&     role that contain the target field (e.g. ACTVT, PS_ACTVT).
*&   - Updates matching field values with the specified activity values
*&     (e.g., *, 03, 08, F4).
*&   - If an object in the role does NOT contain the target field, it
*&     remains completely untouched.
*&   - All other authorization fields under each object (e.g. BUKRS,
*&     WERKS, KOSTL, etc.) are strictly preserved.
*&   - Saves changes via standard PFCG FM PRGN_1251_SAVE_FIELD_VALUES
*&     (Zero direct database updates - 100% standard SAP API compliance).
*&   - Regenerates authorization profiles and displays detailed execution
*&     results in an interactive ALV grid with PFCG hotspots.
*&
*& File format (CSV .csv):
*&   Col 1: Role Name        (e.g., Z_FI_GL_MASTER_MAINT_1000, Z_FI_GL_MASTER_MAINT)
*&   Col 2: Field            (e.g., ACTVT, PS_ACTVT)
*&   Col 3: Value-Low        (e.g., 03, *, 08, F4)
*&   Col 4: Value-High       (optional high value)
*&
*& Author: Antigravity AI (SAP Basis Engineering)
*& Package: $TMP (Local Object) or Custom Package
*&---------------------------------------------------------------------*
REPORT z_role_03c_update_activity.

*----------------------------------------------------------------------*
* 1. TYPES & DATA DEFINITIONS
*----------------------------------------------------------------------*
TYPES: BEGIN OF ty_raw_row,
         col1 TYPE string,
         col2 TYPE string,
         col3 TYPE string,
         col4 TYPE string,
       END OF ty_raw_row.

TYPES: BEGIN OF ty_role_entry,
         agr_name TYPE agr_name,
         item_cnt TYPE i,
       END OF ty_role_entry.

TYPES: BEGIN OF ty_role_actvt,
         agr_name TYPE agr_name,
         field    TYPE xufield,
         val_low  TYPE xuval,
         val_high TYPE xuval,
       END OF ty_role_actvt.

TYPES: BEGIN OF ty_obj_auth,
         object TYPE xuobject,
         auth   TYPE xuauth,
       END OF ty_obj_auth.

TYPES: BEGIN OF ty_invalid_item,
         agr_name TYPE string,
         item     TYPE string,
         reason   TYPE string,
       END OF ty_invalid_item.

TYPES: BEGIN OF ty_alv_result,
         status        TYPE char12,    " Status Icon: @08@ [OK], @09@ [WARN], @0A@ [ERR]
         action        TYPE char12,    " Action: UPDATED / UP-TO-DATE / SIMULATE / ERROR / NO-FIELD
         agr_name      TYPE agr_name,  " Role ID (Hotspot to PFCG)
         role_desc     TYPE agr_title, " Role Description
         parent_agr    TYPE agr_name,  " Parent Master Role (Hotspot to PFCG)
         file_item_cnt TYPE i,         " Number of Activity items in input file for this role
         field_names   TYPE string,    " Field(s) targeted (ACTVT, PS_ACTVT)
         obj_scan_cnt  TYPE i,         " Total objects present in role
         obj_fld_cnt   TYPE i,         " Objects in role containing the target field
         obj_upd_cnt   TYPE i,         " Objects updated with new activity values
         new_val_str   TYPE string,    " Summary of new Activity values (e.g. 03, 08, F4)
         obj_upd_det   TYPE string,    " Summary of updated objects (e.g. F_BKPF_BUK, F_BKPF_KOA...)
         profile       TYPE xuprofile, " Generated Profile Name
         message       TYPE string,    " Execution Log / Status Message
       END OF ty_alv_result.

CONSTANTS: gc_status_ok   TYPE char12 VALUE '@08@ [OK]',
           gc_status_warn TYPE char12 VALUE '@09@ [WARN]',
           gc_status_err  TYPE char12 VALUE '@0A@ [ERR]'.

DATA: gt_raw_rows        TYPE STANDARD TABLE OF ty_raw_row,
      gt_roles           TYPE STANDARD TABLE OF ty_role_entry,
      gt_role_actvts     TYPE SORTED TABLE OF ty_role_actvt
                           WITH NON-UNIQUE KEY agr_name field,
      gt_results         TYPE STANDARD TABLE OF ty_alv_result,
      gt_usorg_map       TYPE SORTED TABLE OF usorg WITH NON-UNIQUE KEY field,
      gt_tactz           TYPE SORTED TABLE OF tactz WITH UNIQUE KEY brobj actvt,
      gt_tactz_objs      TYPE HASHED TABLE OF xuobject WITH UNIQUE KEY table_line,
      gt_oversized_roles TYPE STANDARD TABLE OF string,
      gt_invalid_items   TYPE STANDARD TABLE OF ty_invalid_item.

*----------------------------------------------------------------------*
* 2. SELECTION SCREEN
*----------------------------------------------------------------------*
SELECTION-SCREEN BEGIN OF BLOCK b_file WITH FRAME TITLE b_tit1.
  PARAMETERS: p_file TYPE localfile OBLIGATORY.
SELECTION-SCREEN END OF BLOCK b_file.

SELECTION-SCREEN BEGIN OF BLOCK b_opt WITH FRAME TITLE b_tit2.
  PARAMETERS: p_test   TYPE abap_bool AS CHECKBOX DEFAULT 'X',
              p_genprf TYPE abap_bool AS CHECKBOX DEFAULT 'X',
              p_star   TYPE abap_bool AS CHECKBOX DEFAULT 'X'.
  SELECTION-SCREEN ULINE.
  PARAMETERS: rb_sync  RADIOBUTTON GROUP rmod DEFAULT 'X',
              rb_app   RADIOBUTTON GROUP rmod.
SELECTION-SCREEN END OF BLOCK b_opt.

*----------------------------------------------------------------------*
* 3. INITIALIZATION & SCREEN EVENTS
*----------------------------------------------------------------------*
INITIALIZATION.
  b_tit1 = 'Input Activity CSV File (.csv)'(b01).
  b_tit2 = 'Execution & Profile Generation Options'(b02).

  %_p_file_%_app_%-text   = 'File Path'.
  %_p_test_%_app_%-text   = 'Simulation (Test Run)'.
  %_p_genprf_%_app_%-text = 'Regenerate Auth Profiles'.
  %_p_star_%_app_%-text   = 'Fill All Open Auths with "*"'.
  %_rb_sync_%_app_%-text  = 'Two-Way Sync (Replace Values)'.
  %_rb_app_%_app_%-text   = 'Append Only (Keep Existing)'.

AT SELECTION-SCREEN ON VALUE-REQUEST FOR p_file.
  PERFORM f4_file_open CHANGING p_file.

AT SELECTION-SCREEN ON p_file.
  PERFORM validate_filename USING p_file.

*----------------------------------------------------------------------*
* 4. START-OF-SELECTION
*----------------------------------------------------------------------*
START-OF-SELECTION.
  PERFORM check_authority.
  IF p_test = abap_false.
    CALL FUNCTION 'PRGN_CHK_CLIENT_CUST_SETTING'
      EXCEPTIONS
        no_automatic_recording  = 1
        automatic_recording     = 2
        no_changes_allowed      = 3
        no_transport_allowed    = 4
        no_solman_rfc_available = 5
        rfc_error               = 6
        OTHERS                  = 7.
    IF sy-subrc = 3.
      MESSAGE 'Role changes are not allowed in this client (SCC4 customizing setting).' TYPE 'E'.
    ELSEIF sy-subrc = 5 OR sy-subrc = 6.
      MESSAGE 'Role changes blocked: SolMan CSOL RFC check failed (check client customizing / RFC).' TYPE 'E'.
    ENDIF.
  ENDIF.
  PERFORM load_usorg_mapping.
  PERFORM upload_and_parse_file.
  PERFORM aggregate_input_data.
  PERFORM process_activity_update.
  PERFORM display_alv_results.

*&---------------------------------------------------------------------*
*& Form load_usorg_mapping
*&---------------------------------------------------------------------*
FORM load_usorg_mapping.
  CLEAR: gt_usorg_map, gt_tactz, gt_tactz_objs.
  SELECT * FROM usorg INTO TABLE @gt_usorg_map.
  SELECT * FROM tactz INTO TABLE @gt_tactz.
  LOOP AT gt_tactz INTO DATA(ls_tz).
    INSERT ls_tz-brobj INTO TABLE gt_tactz_objs.
  ENDLOOP.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form f4_file_open
*&---------------------------------------------------------------------*
FORM f4_file_open CHANGING cv_file TYPE localfile.
  DATA: lt_file_table TYPE filetable,
        lv_rc         TYPE i.

  cl_gui_frontend_services=>file_open_dialog(
    EXPORTING
      window_title            = 'Select Role Activity CSV File'
      file_filter             = 'Role Activity CSV (*03c_Activity*.csv)|*03c_Activity*.csv|CSV Files (*.csv)|*.csv|All Files (*.*)|*.*'
    CHANGING
      file_table              = lt_file_table
      rc                      = lv_rc
    EXCEPTIONS
      file_open_dialog_failed = 1
      cntl_error              = 2
      error_no_gui            = 3
      not_supported_by_gui    = 4
      OTHERS                  = 5 ).

  IF sy-subrc = 0 AND lines( lt_file_table ) > 0.
    cv_file = lt_file_table[ 1 ]-filename.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form validate_filename
*&---------------------------------------------------------------------*
FORM validate_filename USING iv_file TYPE localfile.
  DATA: lv_fname TYPE string,
        lt_parts TYPE STANDARD TABLE OF string.

  IF iv_file IS INITIAL.
    RETURN.
  ENDIF.

  lv_fname = iv_file.
  REPLACE ALL OCCURRENCES OF '/' IN lv_fname WITH '\'.
  SPLIT lv_fname AT '\' INTO TABLE lt_parts.
  IF lines( lt_parts ) > 0.
    lv_fname = lt_parts[ lines( lt_parts ) ].
  ENDIF.

  DATA(lv_up) = to_upper( condense( lv_fname ) ).
  IF strlen( lv_up ) <= 4 OR NOT ( lv_up CP '*.CSV' ).
    MESSAGE |Invalid file '{ lv_fname }'. Expected CSV file (*_03c_Activity_converted.csv).| TYPE 'E'.
  ENDIF.

  IF NOT ( lv_up CS '03C_ACTIVITY' OR lv_up CS '_ACTIVITY' )
     OR lv_up CS '01_MASTER' OR lv_up CS '02_DERIVE' OR lv_up CS '03A_ORG'
     OR lv_up CS '03B_AUTH' OR lv_up CS '03B_OBJECT' OR lv_up CS '04_COMPOSITE'
     OR lv_up CS '01_CREATE' OR lv_up CS '02_ASSIGN'.
    MESSAGE |Invalid file '{ lv_fname }' for Z_ROLE_03C_UPDATE_ACTIVITY. Expected '*_03c_Activity_converted.csv'.| TYPE 'E'.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form check_authority
*&---------------------------------------------------------------------*
FORM check_authority.
  DATA(lv_actvt) = COND activ_auth( WHEN p_test = abap_true THEN '03' ELSE '02' ).

  AUTHORITY-CHECK OBJECT 'S_USER_AGR'
    ID 'ACT_GROUP' DUMMY
    ID 'ACTVT'     FIELD lv_actvt.
  IF sy-subrc <> 0.
    MESSAGE |No authorization for roles (S_USER_AGR, ACTVT { lv_actvt }).| TYPE 'E'.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form upload_and_parse_file
*&---------------------------------------------------------------------*
FORM upload_and_parse_file.
  CLEAR gt_raw_rows.

  IF p_file IS INITIAL.
    MESSAGE 'Please specify a file path.' TYPE 'E'.
  ENDIF.

  PERFORM read_csv_file USING p_file.

  IF gt_raw_rows IS INITIAL.
    MESSAGE 'No valid data rows found in input file.' TYPE 'E'.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form read_csv_file
*&---------------------------------------------------------------------*
FORM read_csv_file USING iv_file TYPE localfile.
  DATA: lt_file_records TYPE truxs_t_text_data,
        lv_filepath     TYPE string,
        lv_line         TYPE string,
        lv_line_idx     TYPE i,
        ls_raw          TYPE ty_raw_row.

  lv_filepath = iv_file.

  cl_gui_frontend_services=>gui_upload(
    EXPORTING
      filename                = lv_filepath
      filetype                = 'ASC'
      has_field_separator     = space
      codepage                = '4110'
    CHANGING
      data_tab                = lt_file_records
    EXCEPTIONS
      file_open_error         = 1
      file_read_error         = 2
      no_batch                = 3
      gui_refuse_filetransfer = 4
      invalid_type            = 5
      no_authority            = 6
      unknown_error           = 7
      bad_data_format         = 8
      OTHERS                  = 9 ).

  IF sy-subrc <> 0.
    MESSAGE 'Failed to read CSV file from client workstation.' TYPE 'E'.
  ENDIF.

  DATA(lv_utf8_bom) = cl_abap_conv_in_ce=>uccp( 'FEFF' ).
  DATA: lv_file_delim TYPE c LENGTH 1 VALUE ',',
        lv_delim_set  TYPE abap_bool VALUE abap_false.

  CLEAR lv_line_idx.
  LOOP AT lt_file_records INTO lv_line.
    IF sy-tabix = 1 AND lv_line IS NOT INITIAL AND lv_line(1) = lv_utf8_bom.
      SHIFT lv_line LEFT BY 1 PLACES.
    ENDIF.
    REPLACE ALL OCCURRENCES OF cl_abap_char_utilities=>cr_lf(1) IN lv_line WITH ''.
    IF lv_line IS INITIAL.
      CONTINUE.
    ENDIF.
    lv_line_idx = lv_line_idx + 1.

    IF lv_delim_set = abap_false.
      PERFORM detect_csv_delimiter USING lv_line CHANGING lv_file_delim.
      lv_delim_set = abap_true.
    ENDIF.

    CLEAR ls_raw.
    PERFORM parse_csv_line USING lv_line lv_file_delim
                           CHANGING ls_raw-col1 ls_raw-col2 ls_raw-col3 ls_raw-col4.

    " Validate & skip header row (avoid rejecting headerless data like Z_FI_GL_MASTER_MAINT_1000)
    DATA(lv_c1_up) = to_upper( ls_raw-col1 ).
    DATA(lv_c2_up) = to_upper( ls_raw-col2 ).
    IF lv_line_idx = 1.
      IF lv_c2_up = 'OBJECT-FIELD' OR lv_c2_up = 'OBJECT_FIELD'
         OR lv_c2_up = 'ORG_LEVEL' OR lv_c2_up = 'ORG LEVEL VARIABLE' OR lv_c2_up = 'ORG_LEVEL_VARIABLE'
         OR lv_c2_up = 'ROLE DESCRIPTION' OR lv_c2_up = 'DERIVED ROLE'
         OR lv_c2_up = 'DERIVED ROLE DESCRIPTION' OR lv_c2_up = 'COMPOSITE ROLE DESCRIPTION'
         OR lv_c1_up = 'MASTER ROLE' OR lv_c1_up = 'MASTER_ROLE'
         OR lv_c1_up = 'COMPOSITE ROLE' OR lv_c1_up = 'COMPOSITE ROLE NAME'
         OR lv_c1_up = 'USERNAME' OR lv_c1_up = 'USER NAME'.
        MESSAGE 'Invalid CSV header for Z_ROLE_03C_UPDATE_ACTIVITY. Expected: Role, Field, value-low, value-high.' TYPE 'E'.
      ENDIF.
      IF ( lv_c1_up = 'ROLE' OR lv_c1_up = 'ROLE NAME' OR lv_c1_up = 'ROLE_NAME' )
         AND ( lv_c2_up = 'FIELD' OR lv_c2_up = 'ACTIVITY' OR lv_c2_up = 'ACTVT' ).
        CONTINUE.
      ENDIF.
    ENDIF.
    IF lv_c1_up = 'ROLE' OR lv_c1_up = 'ROLE NAME' OR lv_c1_up = 'ROLE_NAME'
       OR lv_c2_up = 'FIELD'.
      CONTINUE.
    ENDIF.

    IF ls_raw-col1 IS NOT INITIAL AND ls_raw-col2 IS NOT INITIAL.
      APPEND ls_raw TO gt_raw_rows.
    ENDIF.
  ENDLOOP.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form detect_csv_delimiter
*&---------------------------------------------------------------------*
FORM detect_csv_delimiter USING    iv_line  TYPE string
                          CHANGING ev_delim TYPE c.
  DATA: lv_len      TYPE i,
        lv_pos      TYPE i,
        lv_in_q     TYPE abap_bool VALUE abap_false,
        lv_char     TYPE string,
        lv_next     TYPE string,
        lv_cnt_tab  TYPE i,
        lv_cnt_semi TYPE i,
        lv_cnt_com  TYPE i.

  lv_len = strlen( iv_line ).
  lv_pos = 0.
  WHILE lv_pos < lv_len.
    lv_char = substring( val = iv_line off = lv_pos len = 1 ).
    IF lv_char = '"'.
      IF lv_in_q = abap_true AND lv_pos + 1 < lv_len.
        lv_next = substring( val = iv_line off = lv_pos + 1 len = 1 ).
        IF lv_next = '"'.
          lv_pos = lv_pos + 2.
          CONTINUE.
        ENDIF.
      ENDIF.
      lv_in_q = xsdbool( lv_in_q = abap_false ).
    ELSEIF lv_in_q = abap_false.
      IF lv_char = cl_abap_char_utilities=>horizontal_tab.
        lv_cnt_tab = lv_cnt_tab + 1.
      ELSEIF lv_char = ';'.
        lv_cnt_semi = lv_cnt_semi + 1.
      ELSEIF lv_char = ','.
        lv_cnt_com = lv_cnt_com + 1.
      ENDIF.
    ENDIF.
    lv_pos = lv_pos + 1.
  ENDWHILE.

  IF lv_cnt_tab > 0.
    ev_delim = cl_abap_char_utilities=>horizontal_tab.
  ELSEIF lv_cnt_semi > 0 AND lv_cnt_semi >= lv_cnt_com.
    ev_delim = ';'.
  ELSE.
    ev_delim = ','.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form parse_csv_line
*&---------------------------------------------------------------------*
FORM parse_csv_line USING    iv_line  TYPE string
                             iv_delim TYPE c
                    CHANGING ev_col1  TYPE string
                             ev_col2  TYPE string
                             ev_col3  TYPE string
                             ev_col4  TYPE string.
  DATA: lt_tokens TYPE STANDARD TABLE OF string,
        lv_len    TYPE i,
        lv_in_q   TYPE abap_bool VALUE abap_false,
        lv_cur    TYPE string,
        lv_char   TYPE string,
        lv_next   TYPE string,
        lv_idx    TYPE i,
        lv_delim  TYPE c LENGTH 1.

  CLEAR: ev_col1, ev_col2, ev_col3, ev_col4.

  lv_delim = iv_delim.
  IF lv_delim IS INITIAL.
    lv_delim = ','.
  ENDIF.

  lv_len = strlen( iv_line ).
  lv_idx = 0.
  WHILE lv_idx < lv_len.
    lv_char = substring( val = iv_line off = lv_idx len = 1 ).

    IF lv_char = '"'.
      IF lv_in_q = abap_true.
        IF lv_idx + 1 < lv_len.
          lv_next = substring( val = iv_line off = lv_idx + 1 len = 1 ).
          IF lv_next = '"'.
            lv_cur = lv_cur && '"'.
            lv_idx = lv_idx + 2.
            CONTINUE.
          ENDIF.
        ENDIF.
        lv_in_q = abap_false.
      ELSE.
        lv_in_q = abap_true.
      ENDIF.
    ELSEIF lv_char = lv_delim AND lv_in_q = abap_false.
      APPEND lv_cur TO lt_tokens.
      CLEAR lv_cur.
    ELSE.
      lv_cur = lv_cur && lv_char.
    ENDIF.

    lv_idx = lv_idx + 1.
  ENDWHILE.
  APPEND lv_cur TO lt_tokens.

  IF lines( lt_tokens ) >= 1.
    ev_col1 = lt_tokens[ 1 ].
    ev_col1 = to_upper( condense( ev_col1 ) ).
  ENDIF.
  IF lines( lt_tokens ) >= 2.
    ev_col2 = lt_tokens[ 2 ].
    ev_col2 = to_upper( condense( ev_col2 ) ).
  ENDIF.
  IF lines( lt_tokens ) >= 3.
    ev_col3 = lt_tokens[ 3 ].
    DATA(lv_trim_col3) = condense( ev_col3 ).
    IF lv_trim_col3 = ''' ''' OR lv_trim_col3 = '''  '''
       OR lv_trim_col3 = '''   ''' OR lv_trim_col3 = ''''''.
      ev_col3 = ''' '''.
    ELSE.
      ev_col3 = lv_trim_col3.
    ENDIF.
  ENDIF.
  IF lines( lt_tokens ) >= 4.
    ev_col4 = lt_tokens[ 4 ].
    DATA(lv_trim_col4) = condense( ev_col4 ).
    IF lv_trim_col4 = ''' ''' OR lv_trim_col4 = '''  '''
       OR lv_trim_col4 = '''   ''' OR lv_trim_col4 = ''''''.
      ev_col4 = ''' '''.
    ELSE.
      ev_col4 = lv_trim_col4.
    ENDIF.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form aggregate_input_data
*&---------------------------------------------------------------------*
FORM aggregate_input_data.
  DATA: lv_role_raw TYPE string,
        lv_role     TYPE agr_name,
        lv_fld_str  TYPE string,
        lv_field    TYPE xufield,
        lv_low_str  TYPE string,
        lv_high_str TYPE string,
        lv_low      TYPE xuval,
        lv_high     TYPE xuval,
        ls_role_ent TYPE ty_role_entry.

  CLEAR: gt_roles, gt_role_actvts, gt_oversized_roles, gt_invalid_items.

  LOOP AT gt_raw_rows INTO DATA(ls_raw).
    lv_role_raw = to_upper( condense( ls_raw-col1 ) ).
    IF lv_role_raw IS INITIAL.
      CONTINUE.
    ENDIF.
    IF strlen( lv_role_raw ) > 30.
      READ TABLE gt_oversized_roles WITH KEY table_line = lv_role_raw TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        APPEND lv_role_raw TO gt_oversized_roles.
      ENDIF.
      CONTINUE.
    ENDIF.

    lv_role     = lv_role_raw.
    lv_fld_str  = to_upper( condense( ls_raw-col2 ) ).
    lv_low_str  = condense( ls_raw-col3 ).
    lv_high_str = condense( ls_raw-col4 ).

    IF lv_fld_str IS INITIAL.
      CONTINUE.
    ENDIF.

    " Reject OBJECT-FIELD syntax (e.g. F_BKPF_BUK-ACTVT) instead of stripping object and overwriting whole role!
    IF lv_fld_str CS '-'.
      READ TABLE gt_invalid_items WITH KEY agr_name = lv_role_raw item = lv_fld_str TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        APPEND VALUE ty_invalid_item(
          agr_name = lv_role_raw
          item     = lv_fld_str
          reason   = |Object-specific field '{ lv_fld_str }' is not allowed in 03c (would overwrite entire role). Use Z_ROLE_03B_UPDATE_OBJECT instead.|
        ) TO gt_invalid_items.
      ENDIF.
      CONTINUE.
    ENDIF.
    IF strlen( lv_fld_str ) > 10.
      READ TABLE gt_invalid_items WITH KEY agr_name = lv_role_raw item = lv_fld_str TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        APPEND VALUE ty_invalid_item(
          agr_name = lv_role_raw
          item     = lv_fld_str
          reason   = |Field name exceeds SAP 10-character limit: '{ lv_fld_str }'. Skipped.|
        ) TO gt_invalid_items.
      ENDIF.
      CONTINUE.
    ENDIF.
    IF lv_fld_str = 'TCD' OR lv_fld_str = 'AUTHPGMID' OR lv_fld_str = 'AUTHOBJTYP' OR lv_fld_str = 'AUTHOBJNAM'.
      READ TABLE gt_invalid_items WITH KEY agr_name = lv_role_raw item = lv_fld_str TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        APPEND VALUE ty_invalid_item(
          agr_name = lv_role_raw
          item     = lv_fld_str
          reason   = |Field '{ lv_fld_str }' is a transaction/start field, not an activity field. Use Z_ROLE_03B_UPDATE_OBJECT instead.|
        ) TO gt_invalid_items.
      ENDIF.
      CONTINUE.
    ENDIF.
    lv_field = lv_fld_str.

    " Preserve valid empty/space value ' ' or strip Excel formula wrapping (e.g. ="03" -> 03)
    IF lv_low_str = ''' ''' OR lv_low_str = '''  '''
       OR lv_low_str = '''   ''' OR lv_low_str = ''''''.
      lv_low_str = ''' '''.
    ELSEIF lv_low_str CP '="*"' OR lv_low_str CP '=*'.
      REPLACE FIRST OCCURRENCE OF '="' IN lv_low_str WITH ''.
      REPLACE FIRST OCCURRENCE OF '=' IN lv_low_str WITH ''.
      REPLACE ALL OCCURRENCES OF '"' IN lv_low_str WITH ''.
      lv_low_str = condense( lv_low_str ).
    ENDIF.
    IF lv_high_str = ''' ''' OR lv_high_str = '''  '''
       OR lv_high_str = '''   ''' OR lv_high_str = ''''''.
      lv_high_str = ''' '''.
    ELSEIF lv_high_str CP '="*"' OR lv_high_str CP '=*'.
      REPLACE FIRST OCCURRENCE OF '="' IN lv_high_str WITH ''.
      REPLACE FIRST OCCURRENCE OF '=' IN lv_high_str WITH ''.
      REPLACE ALL OCCURRENCES OF '"' IN lv_high_str WITH ''.
      lv_high_str = condense( lv_high_str ).
    ENDIF.

    " Support 'LOW - HIGH' range syntax when col4 is empty
    IF lv_high_str IS INITIAL AND lv_low_str CS ' - '.
      SPLIT lv_low_str AT ' - ' INTO lv_low_str lv_high_str.
      lv_low_str  = condense( lv_low_str ).
      lv_high_str = condense( lv_high_str ).
    ENDIF.

    " Re-normalize empty-quote literal after formula stripping or inline range split
    IF lv_low_str = '''''' OR lv_low_str = ''' '''.
      lv_low_str = ''' '''.
    ENDIF.
    IF lv_high_str = '''''' OR lv_high_str = ''' '''.
      lv_high_str = ''' '''.
    ENDIF.

    " Skip genuinely blank CSV value rows (avoid wiping existing activities in Sync mode)
    IF lv_low_str IS INITIAL AND lv_high_str IS INITIAL.
      CONTINUE.
    ENDIF.

    " Uppercase non-quoted activity values across ALL supported activity fields (ACTVT, PS_ACTVT, etc.)
    IF lv_low_str IS NOT INITIAL AND lv_low_str <> ''' '''.
      TRANSLATE lv_low_str TO UPPER CASE.
    ENDIF.
    IF lv_high_str IS NOT INITIAL AND lv_high_str <> ''' '''.
      TRANSLATE lv_high_str TO UPPER CASE.
    ENDIF.

    " ACTVT / PS_ACTVT normalization: zero-pad 1-digit numbers (Excel strips leading '0') and enforce max 2 chars
    IF lv_field = 'ACTVT' OR lv_field = 'PS_ACTVT'.
      IF strlen( lv_low_str ) = 1 AND lv_low_str CO '0123456789'.
        lv_low_str = |0{ lv_low_str }|.
      ENDIF.
      IF strlen( lv_high_str ) = 1 AND lv_high_str CO '0123456789'.
        lv_high_str = |0{ lv_high_str }|.
      ENDIF.
      IF ( lv_low_str <> ''' ''' AND strlen( lv_low_str ) > 2 )
         OR ( lv_high_str IS NOT INITIAL AND lv_high_str <> ''' ''' AND strlen( lv_high_str ) > 2 ).
        DATA(lv_bad_act_len) = COND string(
          WHEN lv_high_str IS NOT INITIAL THEN |{ lv_low_str }-{ lv_high_str }|
          ELSE lv_low_str ).
        DATA(lv_act_len_key) = |{ lv_fld_str }={ lv_bad_act_len }|.
        READ TABLE gt_invalid_items WITH KEY agr_name = lv_role_raw item = lv_act_len_key TRANSPORTING NO FIELDS.
        IF sy-subrc <> 0.
          APPEND VALUE ty_invalid_item(
            agr_name = lv_role_raw
            item     = lv_act_len_key
            reason   = |Invalid { lv_field } length '{ lv_bad_act_len }' (max 2 chars).|
          ) TO gt_invalid_items.
        ENDIF.
        CONTINUE.
      ENDIF.
    ENDIF.

    " Generic range-integrity validation for ALL activity fields (ACTVT, PS_ACTVT, etc.)
    DATA(lv_act_lo_cmp) = COND string( WHEN lv_low_str  = ''' ''' THEN ` ` ELSE lv_low_str ).
    DATA(lv_act_hi_cmp) = COND string( WHEN lv_high_str = ''' ''' THEN ` ` ELSE lv_high_str ).
    IF ( lv_low_str = '*' AND lv_high_str IS NOT INITIAL )
       OR ( lv_high_str IS NOT INITIAL
            AND ( lv_low_str IS INITIAL
                  OR lv_low_str CA '*+'
                  OR lv_high_str CA '*+'
                  OR lv_low_str CS ' - '
                  OR lv_high_str CS ' - '
                  OR lv_act_lo_cmp > lv_act_hi_cmp ) ).
      DATA(lv_bad_rng) = COND string(
        WHEN lv_high_str IS NOT INITIAL THEN |{ lv_low_str }-{ lv_high_str }|
        ELSE lv_low_str ).
      DATA(lv_act_key) = |{ lv_fld_str }={ lv_bad_rng }|.
      READ TABLE gt_invalid_items WITH KEY agr_name = lv_role_raw item = lv_act_key TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        APPEND VALUE ty_invalid_item(
          agr_name = lv_role_raw
          item     = lv_act_key
          reason   = |Invalid value/range '{ lv_bad_rng }' for { lv_fld_str } (low/high invalid or wildcard in range).|
        ) TO gt_invalid_items.
      ENDIF.
      CONTINUE.
    ENDIF.

    IF strlen( lv_low_str ) > 40 OR strlen( lv_high_str ) > 40.
      DATA(lv_len_rng) = COND string(
        WHEN lv_high_str IS NOT INITIAL THEN |{ lv_low_str }-{ lv_high_str }|
        ELSE lv_low_str ).
      DATA(lv_len_key) = |{ lv_fld_str }={ lv_len_rng }|.
      READ TABLE gt_invalid_items WITH KEY agr_name = lv_role_raw item = lv_len_key TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        APPEND VALUE ty_invalid_item(
          agr_name = lv_role_raw
          item     = lv_len_key
          reason   = |Value exceeds SAP 40-char limit for '{ lv_fld_str }'. Skipped.|
        ) TO gt_invalid_items.
      ENDIF.
      CONTINUE.
    ENDIF.

    lv_low  = lv_low_str.
    lv_high = lv_high_str.

    " Deduplicate identical (agr_name, field, val_low, val_high) CSV rows
    DATA(lv_dup_act) = abap_false.
    LOOP AT gt_role_actvts TRANSPORTING NO FIELDS
      WHERE agr_name = lv_role AND field = lv_field
        AND val_low = lv_low AND val_high = lv_high.
      lv_dup_act = abap_true.
      EXIT.
    ENDLOOP.
    IF lv_dup_act = abap_true.
      CONTINUE.
    ENDIF.

    " Maintain Role Header count
    READ TABLE gt_roles ASSIGNING FIELD-SYMBOL(<ls_r>) WITH KEY agr_name = lv_role.
    IF sy-subrc = 0.
      <ls_r>-item_cnt = <ls_r>-item_cnt + 1.
    ELSE.
      CLEAR ls_role_ent.
      ls_role_ent-agr_name = lv_role.
      ls_role_ent-item_cnt = 1.
      APPEND ls_role_ent TO gt_roles.
    ENDIF.

    " Insert into sorted role activity table
    INSERT VALUE ty_role_actvt(
      agr_name = lv_role
      field    = lv_field
      val_low  = lv_low
      val_high = lv_high
    ) INTO TABLE gt_role_actvts.
  ENDLOOP.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form process_activity_update
*&---------------------------------------------------------------------*
FORM process_activity_update.
  DATA: ls_res           TYPE ty_alv_result,
        lt_pt1250        TYPE STANDARD TABLE OF pt1250,
        lt_pt1251        TYPE STANDARD TABLE OF pt1251,
        lt_bapiret       TYPE STANDARD TABLE OF bapiret2,
        lv_agr_chk       TYPE agr_name,
        lv_parent_chk    TYPE agr_name,
        lt_obj_auth      TYPE STANDARD TABLE OF ty_obj_auth,
        lt_active_1250   TYPE SORTED TABLE OF ty_obj_auth WITH NON-UNIQUE KEY object auth,
        lt_flds          TYPE STANDARD TABLE OF xufield,
        lt_obj_all       TYPE STANDARD TABLE OF xuobject,
        lt_matched_objs  TYPE STANDARD TABLE OF xuobject,
        lt_seen_vals     TYPE HASHED TABLE OF string WITH UNIQUE KEY table_line,
        lt_seen_upd_objs TYPE HASHED TABLE OF xuobject WITH UNIQUE KEY table_line,
        lv_role_modified TYPE abap_bool,
        lv_org_skipped   TYPE string,
        lv_tech_skipped  TYPE i,
        lv_tech_det      TYPE string,
        lt_seen_tech     TYPE HASHED TABLE OF xuobject WITH UNIQUE KEY table_line,
        lv_basis_skipped TYPE i,
        lv_basis_det     TYPE string,
        lt_seen_basis    TYPE HASHED TABLE OF xuobject WITH UNIQUE KEY table_line,
        lv_elig_cnt      TYPE i,
        lv_upd_cnt       TYPE i,
        lv_upd_det       TYPE string,
        lv_vals_str      TYPE string,
        lv_flds_str      TYPE string,
        lv_mod1250       TYPE abap_bool,
        lv_save_err      TYPE string,
        lv_gen_subrc     TYPE sy-subrc,
        lv_gen_err       TYPE string,
        lv_chk_color     TYPE char10,
        lv_chk_msg       TYPE c LENGTH 255,
        lv_sval_abort    TYPE abap_bool,
        lv_sval_msg      TYPE string.

  CLEAR gt_results.

  LOOP AT gt_oversized_roles INTO DATA(lv_bad_role).
    CLEAR ls_res.
    ls_res-status   = gc_status_err.
    ls_res-action   = 'ERROR'.
    ls_res-agr_name = lv_bad_role.
    ls_res-message  = |Role name exceeds SAP 30-character limit: '{ lv_bad_role }'.|.
    APPEND ls_res TO gt_results.
  ENDLOOP.

  LOOP AT gt_invalid_items INTO DATA(ls_bad_fld).
    CLEAR ls_res.
    ls_res-status   = gc_status_err.
    ls_res-action   = 'ERROR'.
    ls_res-agr_name = ls_bad_fld-agr_name.
    ls_res-message  = ls_bad_fld-reason.
    APPEND ls_res TO gt_results.
  ENDLOOP.

  LOOP AT gt_roles INTO DATA(ls_role).
    " Atomic per-role safety: block updating any role that had invalid CSV row(s)
    IF line_exists( gt_invalid_items[ agr_name = ls_role-agr_name ] ).
      CLEAR ls_res.
      ls_res-status        = gc_status_err.
      ls_res-action        = 'SKIPPED'.
      ls_res-agr_name      = ls_role-agr_name.
      ls_res-file_item_cnt = ls_role-item_cnt.
      ls_res-message       = |Role '{ ls_role-agr_name }' aborted: CSV contains invalid row(s) listed above. Fix CSV and retry.|.
      APPEND ls_res TO gt_results.
      CONTINUE.
    ENDIF.
    CLEAR: ls_res, lt_pt1250, lt_pt1251, lt_bapiret,
           lv_agr_chk, lv_parent_chk, lt_obj_auth, lt_active_1250,
           lt_flds, lt_obj_all, lt_matched_objs, lt_seen_vals, lt_seen_upd_objs,
           lv_role_modified, lv_org_skipped, lv_tech_skipped, lv_tech_det, lt_seen_tech,
           lv_basis_skipped, lv_basis_det, lt_seen_basis, lv_elig_cnt,
           lv_upd_cnt, lv_upd_det, lv_vals_str, lv_flds_str, lv_mod1250, lv_save_err,
           lv_gen_subrc, lv_gen_err, lv_chk_color, lv_chk_msg,
           lv_sval_abort, lv_sval_msg.

    ls_res-agr_name      = ls_role-agr_name.
    ls_res-file_item_cnt = ls_role-item_cnt.

    " -----------------------------------------------------------------
    " 0. Per-Role Authority Check
    " -----------------------------------------------------------------
    DATA(lv_req_actvt) = COND activ_auth( WHEN p_test = abap_true THEN '03' ELSE '02' ).
    AUTHORITY-CHECK OBJECT 'S_USER_AGR'
      ID 'ACT_GROUP' FIELD ls_role-agr_name
      ID 'ACTVT'     FIELD lv_req_actvt.
    IF sy-subrc <> 0.
      ls_res-status  = gc_status_err.
      ls_res-action  = 'ERROR'.
      ls_res-message = |No authorization for role '{ ls_role-agr_name }' (S_USER_AGR, ACTVT { lv_req_actvt }).|.
      APPEND ls_res TO gt_results.
      CONTINUE.
    ENDIF.

    " -----------------------------------------------------------------
    " 1. Validate Role in SAP
    " -----------------------------------------------------------------
    SELECT SINGLE agr_name, parent_agr FROM agr_define
      INTO ( @lv_agr_chk, @lv_parent_chk )
      WHERE agr_name = @ls_role-agr_name.
    IF sy-subrc <> 0 OR lv_agr_chk IS INITIAL.
      ls_res-status  = gc_status_err.
      ls_res-action  = 'ERROR'.
      ls_res-message = |Role '{ ls_role-agr_name }' does not exist in SAP.|.
      APPEND ls_res TO gt_results.
      CONTINUE.
    ENDIF.

    DATA(lv_coll_flag) = VALUE agr_flags-flag_value( ).
    SELECT SINGLE flag_value FROM agr_flags INTO @lv_coll_flag
      WHERE agr_name = @ls_role-agr_name AND flag_type = 'COLL_AGR'.
    IF sy-subrc = 0 AND lv_coll_flag = 'X'.
      ls_res-status  = gc_status_warn.
      ls_res-action  = 'COMPOSITE'.
      ls_res-message = |Role '{ ls_role-agr_name }' is a Composite Role (no direct auth objects). Skipped.|.
      APPEND ls_res TO gt_results.
      CONTINUE.
    ENDIF.

    ls_res-parent_agr = lv_parent_chk.

    DATA(lv_is_master_role) = abap_false.
    IF lv_parent_chk IS INITIAL.
      SELECT SINGLE agr_name FROM agr_define INTO @DATA(lv_ch_chk)
        WHERE parent_agr = @ls_role-agr_name.
      IF sy-subrc = 0.
        lv_is_master_role = abap_true.
      ENDIF.
    ENDIF.

    SELECT SINGLE text FROM agr_texts INTO @ls_res-role_desc
      WHERE agr_name = @ls_role-agr_name AND spras = @sy-langu AND line = '00000'.
    IF sy-subrc <> 0.
      SELECT SINGLE text FROM agr_texts INTO @ls_res-role_desc
        WHERE agr_name = @ls_role-agr_name AND line = '00000'.
    ENDIF.

    " TOCTOU Prevention (03C-3): Enqueue role BEFORE reading AGR_1250/1251 in Real Execution
    DATA(lv_enq_held) = abap_false.
    IF p_test = abap_false.
      CALL FUNCTION 'PRGN_ACTIVITY_GROUP_ENQUEUE'
        EXPORTING
          activity_group          = ls_role-agr_name
          chk_setting             = space
          no_dialog               = 'X'
        EXCEPTIONS
          foreign_lock            = 1
          system_error            = 2
          transport_check_problem = 3
          OTHERS                  = 4.
      IF sy-subrc <> 0.
        ls_res-status  = gc_status_err.
        ls_res-action  = 'ERROR'.
        ls_res-message = |Role '{ ls_role-agr_name }' is locked or cannot be enqueued (sy-subrc = { sy-subrc }).|.
        APPEND ls_res TO gt_results.
        CONTINUE.
      ENDIF.
      lv_enq_held = abap_true.
    ENDIF.

    " -----------------------------------------------------------------
    " 2. Read Existing Authorization Objects & Field Values via PFCG FM
    " -----------------------------------------------------------------
    CALL FUNCTION 'PRGN_CLEAR_BUFFER'.

    CALL FUNCTION 'PRGN_1250_READ_AUTH_DATA'
      EXPORTING
        activity_group    = ls_role-agr_name
        no_texts          = 'X'
      TABLES
        auth_data         = lt_pt1250
      EXCEPTIONS
        no_data_available = 1
        OTHERS            = 2.

    IF sy-subrc = 2.
      IF lv_enq_held = abap_true.
        CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
          EXPORTING
            activity_group = ls_role-agr_name
          EXCEPTIONS
            OTHERS         = 0.
      ENDIF.
      ls_res-status  = gc_status_err.
      ls_res-action  = 'ERROR'.
      ls_res-message = |Failed to read AGR_1250 auth data for role '{ ls_role-agr_name }'.|.
      APPEND ls_res TO gt_results.
      CONTINUE.
    ENDIF.

    CALL FUNCTION 'PRGN_1251_READ_FIELD_VALUES'
      EXPORTING
        activity_group    = ls_role-agr_name
      TABLES
        field_values      = lt_pt1251
      EXCEPTIONS
        no_data_available = 1
        OTHERS            = 2.

    IF sy-subrc = 2.
      IF lv_enq_held = abap_true.
        CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
          EXPORTING
            activity_group = ls_role-agr_name
          EXCEPTIONS
            OTHERS         = 0.
      ENDIF.
      ls_res-status  = gc_status_err.
      ls_res-action  = 'ERROR'.
      ls_res-message = |Failed to read AGR_1251 field values for role '{ ls_role-agr_name }' (sy-subrc = 2).|.
      APPEND ls_res TO gt_results.
      CONTINUE.
    ENDIF.
    IF sy-subrc = 1 OR lt_pt1251 IS INITIAL.
      IF lv_enq_held = abap_true.
        CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
          EXPORTING
            activity_group = ls_role-agr_name
          EXCEPTIONS
            OTHERS         = 0.
      ENDIF.
      ls_res-status  = gc_status_warn.
      ls_res-action  = 'NO-AUTH'.
      ls_res-message = |No authorization data maintained in role '{ ls_role-agr_name }'.|.
      APPEND ls_res TO gt_results.
      CONTINUE.
    ENDIF.

    " Derive active (object, auth) pairs directly from lt_pt1250 (no redundant DB SELECT)
    LOOP AT lt_pt1250 INTO DATA(ls_a50_act) WHERE deleted = space AND copied <> 'I'.
      INSERT VALUE ty_obj_auth( object = ls_a50_act-object auth = ls_a50_act-auth ) INTO TABLE lt_active_1250.
    ENDLOOP.

    LOOP AT lt_pt1251 INTO DATA(ls_p_scan) WHERE deleted = space AND copied <> 'I'.
      IF line_exists( lt_active_1250[ object = ls_p_scan-object auth = ls_p_scan-auth ] ).
        READ TABLE lt_obj_all WITH KEY table_line = ls_p_scan-object TRANSPORTING NO FIELDS.
        IF sy-subrc <> 0.
          APPEND ls_p_scan-object TO lt_obj_all.
        ENDIF.
      ENDIF.
    ENDLOOP.
    ls_res-obj_scan_cnt = lines( lt_obj_all ).

    " -----------------------------------------------------------------
    " 3. Identify Distinct Target Field(s) for this Role from CSV
    " -----------------------------------------------------------------
    LOOP AT gt_role_actvts INTO DATA(ls_ra) WHERE agr_name = ls_role-agr_name.
      READ TABLE lt_flds WITH KEY table_line = ls_ra-field TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        APPEND ls_ra-field TO lt_flds.
        IF lv_flds_str IS INITIAL.
          lv_flds_str = ls_ra-field.
        ELSE.
          lv_flds_str = |{ lv_flds_str }, { ls_ra-field }|.
        ENDIF.
      ENDIF.

      DATA(lv_val_item) = COND string(
        WHEN ls_ra-val_high IS NOT INITIAL
        THEN |{ ls_ra-val_low }-{ ls_ra-val_high }|
        ELSE |{ ls_ra-val_low }| ).
      IF NOT line_exists( lt_seen_vals[ table_line = lv_val_item ] ).
        INSERT lv_val_item INTO TABLE lt_seen_vals.
        IF lv_vals_str IS INITIAL.
          lv_vals_str = lv_val_item.
        ELSEIF strlen( lv_vals_str ) < 60.
          lv_vals_str = |{ lv_vals_str }, { lv_val_item }|.
        ENDIF.
      ENDIF.
    ENDLOOP.

    ls_res-field_names = lv_flds_str.
    ls_res-new_val_str = lv_vals_str.

    " -----------------------------------------------------------------
    " 4. Scan and Match: Strictly block Org-Level fields (USORG)
    " -----------------------------------------------------------------
    LOOP AT lt_flds INTO DATA(lv_target_field).
      IF line_exists( gt_usorg_map[ field = lv_target_field ] ).
        IF lv_org_skipped IS INITIAL.
          lv_org_skipped = lv_target_field.
        ELSE.
          lv_org_skipped = |{ lv_org_skipped }, { lv_target_field }|.
        ENDIF.
        CONTINUE.
      ENDIF.

      CLEAR lt_obj_auth.
      LOOP AT lt_pt1251 INTO DATA(ls_pt)
        WHERE field = lv_target_field AND deleted = space AND copied <> 'I'.
        IF ls_pt-object = 'S_START'.
          CONTINUE.
        ENDIF.
        IF NOT line_exists( lt_active_1250[ object = ls_pt-object auth = ls_pt-auth ] ).
          CONTINUE.
        ENDIF.
        " Protect sensitive Basis/Security objects from bulk field overwrite (ALL fields, not just ACTVT)
        IF ls_pt-object = 'S_RFC'      OR ls_pt-object = 'S_RFCACL'
           OR ls_pt-object = 'S_RFC_ADM'  OR ls_pt-object = 'S_GUI'
           OR ls_pt-object = 'S_TABU_DIS' OR ls_pt-object = 'S_TABU_NAM'
           OR ls_pt-object = 'S_TABU_LIN' OR ls_pt-object = 'S_DEVELOP'
           OR ls_pt-object = 'S_DATASET'  OR ls_pt-object = 'S_TRANSPRT'
           OR ls_pt-object = 'S_RZL_ADM'  OR ls_pt-object = 'S_C_FUNCT'
           OR ls_pt-object = 'S_ICF_ADM'  OR ls_pt-object = 'S_DBCON'
           OR ls_pt-object CP 'S_USER_*'.
          IF NOT line_exists( lt_seen_basis[ table_line = ls_pt-object ] ).
            INSERT ls_pt-object INTO TABLE lt_seen_basis.
            lv_basis_skipped = lv_basis_skipped + 1.
            IF lv_basis_det IS INITIAL.
              lv_basis_det = ls_pt-object.
            ELSEIF strlen( lv_basis_det ) < 120.
              lv_basis_det = |{ lv_basis_det }, { ls_pt-object }|.
            ENDIF.
          ENDIF.
          CONTINUE.
        ENDIF.
        READ TABLE lt_obj_auth WITH KEY object = ls_pt-object auth = ls_pt-auth TRANSPORTING NO FIELDS.
        IF sy-subrc <> 0.
          APPEND VALUE ty_obj_auth( object = ls_pt-object auth = ls_pt-auth ) TO lt_obj_auth.
        ENDIF.
        READ TABLE lt_matched_objs WITH KEY table_line = ls_pt-object TRANSPORTING NO FIELDS.
        IF sy-subrc <> 0.
          APPEND ls_pt-object TO lt_matched_objs.
        ENDIF.
      ENDLOOP.

      IF lt_obj_auth IS INITIAL.
        CONTINUE.
      ENDIF.

      DATA: lt_csv_vals TYPE STANDARD TABLE OF ty_role_actvt.
      CLEAR lt_csv_vals.
      LOOP AT gt_role_actvts INTO DATA(ls_tv)
        WHERE agr_name = ls_role-agr_name AND field = lv_target_field.
        READ TABLE lt_csv_vals WITH KEY val_low = ls_tv-val_low val_high = ls_tv-val_high TRANSPORTING NO FIELDS.
        IF sy-subrc <> 0.
          APPEND ls_tv TO lt_csv_vals.
        ENDIF.
      ENDLOOP.

      LOOP AT lt_obj_auth INTO DATA(ls_oa).
        DATA: lt_current_vals TYPE STANDARD TABLE OF pt1251,
              lt_obj_csv_vals TYPE STANDARD TABLE OF ty_role_actvt,
              lt_target_vals  TYPE STANDARD TABLE OF ty_role_actvt.
        CLEAR: lt_current_vals, lt_obj_csv_vals, lt_target_vals.

        " Strict discrete TACTZ expansion & guard for ACTVT (no out-of-TACTZ bounds written!)
        IF lv_target_field = 'ACTVT' AND line_exists( gt_tactz_objs[ table_line = ls_oa-object ] ).
          LOOP AT lt_csv_vals INTO DATA(ls_tz_chk).
            IF ls_tz_chk-val_low = '*' AND ls_tz_chk-val_high IS INITIAL.
              READ TABLE lt_obj_csv_vals WITH KEY val_low = '*' val_high = space TRANSPORTING NO FIELDS.
              IF sy-subrc <> 0.
                APPEND ls_tz_chk TO lt_obj_csv_vals.
              ENDIF.
            ELSEIF ls_tz_chk-val_high IS NOT INITIAL.
              DATA(lv_tz_lo) = CONV activ_auth( ls_tz_chk-val_low ).
              DATA(lv_tz_hi) = CONV activ_auth( ls_tz_chk-val_high ).
              LOOP AT gt_tactz INTO DATA(ls_tz_r)
                WHERE brobj = ls_oa-object
                  AND actvt >= lv_tz_lo
                  AND actvt <= lv_tz_hi.
                READ TABLE lt_obj_csv_vals
                  WITH KEY val_low = ls_tz_r-actvt val_high = space TRANSPORTING NO FIELDS.
                IF sy-subrc <> 0.
                  APPEND VALUE ty_role_actvt(
                    agr_name = ls_tz_chk-agr_name
                    field    = ls_tz_chk-field
                    val_low  = ls_tz_r-actvt
                    val_high = space
                  ) TO lt_obj_csv_vals.
                ENDIF.
              ENDLOOP.
            ELSEIF ls_tz_chk-val_low CA '*+'.
              DATA(lv_tz_pat) = condense( CONV string( ls_tz_chk-val_low ) ).
              IF lv_tz_pat CO 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789*+'.
                LOOP AT gt_tactz INTO ls_tz_r WHERE brobj = ls_oa-object.
                  DATA(lv_tz_act_str) = condense( CONV string( ls_tz_r-actvt ) ).
                  IF lv_tz_act_str CP lv_tz_pat.
                    READ TABLE lt_obj_csv_vals
                      WITH KEY val_low = ls_tz_r-actvt val_high = space TRANSPORTING NO FIELDS.
                    IF sy-subrc <> 0.
                      APPEND VALUE ty_role_actvt(
                        agr_name = ls_tz_chk-agr_name
                        field    = ls_tz_chk-field
                        val_low  = ls_tz_r-actvt
                        val_high = space
                      ) TO lt_obj_csv_vals.
                    ENDIF.
                  ENDIF.
                ENDLOOP.
              ENDIF.
            ELSE.
              DATA(lv_tz_str) = condense( CONV string( ls_tz_chk-val_low ) ).
              IF strlen( lv_tz_str ) <= 2
                 AND line_exists( gt_tactz[ brobj = ls_oa-object actvt = ls_tz_chk-val_low ] ).
                READ TABLE lt_obj_csv_vals
                  WITH KEY val_low = ls_tz_chk-val_low val_high = space TRANSPORTING NO FIELDS.
                IF sy-subrc <> 0.
                  APPEND ls_tz_chk TO lt_obj_csv_vals.
                ENDIF.
              ENDIF.
            ENDIF.
          ENDLOOP.
          IF lt_obj_csv_vals IS INITIAL.
            IF NOT line_exists( lt_seen_tech[ table_line = ls_oa-object ] ).
              INSERT ls_oa-object INTO TABLE lt_seen_tech.
              lv_tech_skipped = lv_tech_skipped + 1.
              IF lv_tech_det IS INITIAL.
                lv_tech_det = ls_oa-object.
              ELSEIF strlen( lv_tech_det ) < 100.
                lv_tech_det = |{ lv_tech_det }, { ls_oa-object }|.
              ENDIF.
            ENDIF.
            CONTINUE.
          ENDIF.
        ELSE.
          lt_obj_csv_vals = lt_csv_vals.
        ENDIF.
        lv_elig_cnt = lv_elig_cnt + 1.

        LOOP AT lt_pt1251 INTO DATA(ls_cur)
          WHERE object = ls_oa-object AND auth = ls_oa-auth AND field = lv_target_field
            AND deleted = space AND copied <> 'I'.
          APPEND ls_cur TO lt_current_vals.
        ENDLOOP.

        IF rb_app = abap_true.
          LOOP AT lt_current_vals INTO DATA(ls_cur_app)
            WHERE low IS NOT INITIAL OR high IS NOT INITIAL.
            READ TABLE lt_target_vals WITH KEY val_low = ls_cur_app-low val_high = ls_cur_app-high TRANSPORTING NO FIELDS.
            IF sy-subrc <> 0.
              APPEND VALUE ty_role_actvt(
                agr_name = ls_role-agr_name
                field    = lv_target_field
                val_low  = ls_cur_app-low
                val_high = ls_cur_app-high
              ) TO lt_target_vals.
            ENDIF.
          ENDLOOP.
        ENDIF.

        LOOP AT lt_obj_csv_vals INTO DATA(ls_cv).
          READ TABLE lt_target_vals WITH KEY val_low = ls_cv-val_low val_high = ls_cv-val_high TRANSPORTING NO FIELDS.
          IF sy-subrc <> 0.
            APPEND ls_cv TO lt_target_vals.
          ENDIF.
        ENDLOOP.

        DATA(lv_obj_changed) = abap_false.
        IF lines( lt_current_vals ) <> lines( lt_target_vals ).
          lv_obj_changed = abap_true.
        ELSE.
          LOOP AT lt_target_vals INTO DATA(ls_nv).
            READ TABLE lt_current_vals WITH KEY low = ls_nv-val_low high = ls_nv-val_high TRANSPORTING NO FIELDS.
            IF sy-subrc <> 0.
              lv_obj_changed = abap_true.
              EXIT.
            ENDIF.
          ENDLOOP.
        ENDIF.

        lv_sval_abort = abap_false.
        lv_sval_msg   = ``.
        IF lv_obj_changed = abap_true.
          LOOP AT lt_target_vals INTO DATA(ls_sv_chk).
            READ TABLE lt_current_vals WITH KEY low = ls_sv_chk-val_low high = ls_sv_chk-val_high
              TRANSPORTING NO FIELDS.
            IF sy-subrc = 0.
              CONTINUE.
            ENDIF.
            PERFORM check_act_s_user_val USING ls_oa-object lv_target_field
                                               ls_sv_chk-val_low ls_sv_chk-val_high
                                         CHANGING lv_sval_abort lv_sval_msg.
            IF lv_sval_abort = abap_true.
              EXIT.
            ENDIF.
          ENDLOOP.
          IF lv_sval_abort = abap_false.
            LOOP AT lt_current_vals INTO DATA(ls_sv_old)
              WHERE ( low IS NOT INITIAL OR high IS NOT INITIAL )
                AND low <> '-1' AND low <> '$'.
              READ TABLE lt_target_vals WITH KEY val_low = ls_sv_old-low val_high = ls_sv_old-high
                TRANSPORTING NO FIELDS.
              IF sy-subrc <> 0.
                PERFORM check_act_s_user_val USING ls_oa-object lv_target_field
                                                   ls_sv_old-low ls_sv_old-high
                                             CHANGING lv_sval_abort lv_sval_msg.
                IF lv_sval_abort = abap_true.
                  EXIT.
                ENDIF.
              ENDIF.
            ENDLOOP.
          ENDIF.
          IF lv_sval_abort = abap_true.
            EXIT.
          ENDIF.

          lv_upd_cnt       = lv_upd_cnt + 1.
          lv_role_modified = abap_true.

          IF NOT line_exists( lt_seen_upd_objs[ table_line = ls_oa-object ] ).
            INSERT ls_oa-object INTO TABLE lt_seen_upd_objs.
            IF lv_upd_det IS INITIAL.
              lv_upd_det = |{ ls_oa-object }|.
            ELSEIF strlen( lv_upd_det ) < 150.
              lv_upd_det = |{ lv_upd_det }, { ls_oa-object }|.
            ENDIF.
          ENDIF.

          " TPR_ST_MOD: keep 'U' on manual rows/headers; overriding populated 'S'/'M' sets uniform 'M'; open sets 'G'
          DATA(lv_has_u_fld)    = abap_false.
          DATA(lv_overrode_std) = abap_false.
          LOOP AT lt_current_vals INTO DATA(ls_chk_mod).
            IF ls_chk_mod-modified = 'U'.
              lv_has_u_fld = abap_true.
            ELSEIF ( ls_chk_mod-modified = 'S' AND ( ls_chk_mod-low IS NOT INITIAL OR ls_chk_mod-high IS NOT INITIAL ) )
                   OR ls_chk_mod-modified = 'M'.
              lv_overrode_std = abap_true.
            ENDIF.
          ENDLOOP.

          DATA(lv_fld_mod) = COND char1(
            WHEN lv_has_u_fld = abap_true THEN 'U'
            WHEN lv_overrode_std = abap_true THEN 'M'
            ELSE 'G' ).
          LOOP AT lt_pt1250 ASSIGNING FIELD-SYMBOL(<ls_a50>)
            WHERE object = ls_oa-object AND auth = ls_oa-auth
              AND deleted = space AND copied <> 'I'.
            IF <ls_a50>-modified = 'U' OR lv_has_u_fld = abap_true.
              lv_fld_mod = 'U'.
              IF <ls_a50>-modified <> 'U'.
                <ls_a50>-modified = 'U'.
                <ls_a50>-neu      = COND #( WHEN <ls_a50>-neu IS NOT INITIAL THEN <ls_a50>-neu ELSE 'O' ).
                lv_mod1250        = abap_true.
              ENDIF.
            ELSEIF lv_overrode_std = abap_true.
              lv_fld_mod = 'M'.
              IF <ls_a50>-modified <> 'M'.
                <ls_a50>-modified = 'M'.
                <ls_a50>-neu      = COND #( WHEN <ls_a50>-neu IS NOT INITIAL THEN <ls_a50>-neu ELSE 'O' ).
                lv_mod1250        = abap_true.
              ENDIF.
            ELSE.
              lv_fld_mod = 'G'.
              IF <ls_a50>-modified = 'S'.
                <ls_a50>-modified = 'G'.
                <ls_a50>-neu      = COND #( WHEN <ls_a50>-neu IS NOT INITIAL THEN <ls_a50>-neu ELSE 'O' ).
                lv_mod1250        = abap_true.
              ENDIF.
            ENDIF.
            EXIT.
          ENDLOOP.

          READ TABLE lt_current_vals INTO DATA(ls_tmpl) INDEX 1.

          DELETE lt_pt1251 WHERE object = ls_oa-object AND auth = ls_oa-auth
                             AND field = lv_target_field
                             AND deleted = space AND copied <> 'I'.

          LOOP AT lt_target_vals INTO DATA(ls_ins).
            DATA(ls_new_51) = ls_tmpl.
            ls_new_51-low      = ls_ins-val_low.
            ls_new_51-high     = ls_ins-val_high.
            ls_new_51-modified = lv_fld_mod.
            READ TABLE lt_current_vals INTO DATA(ls_orig_v)
              WITH KEY low = ls_ins-val_low high = ls_ins-val_high.
            IF sy-subrc = 0 AND ls_orig_v-neu IS NOT INITIAL.
              ls_new_51-neu = ls_orig_v-neu.
            ELSE.
              ls_new_51-neu = COND #( WHEN ls_tmpl-neu IS NOT INITIAL THEN ls_tmpl-neu ELSE 'O' ).
            ENDIF.
            APPEND ls_new_51 TO lt_pt1251.
          ENDLOOP.
        ENDIF.
      ENDLOOP.
      IF lv_sval_abort = abap_true.
        EXIT.
      ENDIF.
    ENDLOOP.

    IF lv_sval_abort = abap_true.
      IF lv_enq_held = abap_true.
        CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
          EXPORTING
            activity_group = ls_role-agr_name
          EXCEPTIONS
            OTHERS         = 0.
      ENDIF.
      ls_res-status  = gc_status_err.
      ls_res-action  = 'ERROR'.
      ls_res-message = lv_sval_msg.
      APPEND ls_res TO gt_results.
      CONTINUE.
    ENDIF.

    ls_res-obj_fld_cnt = lines( lt_matched_objs ).
    ls_res-obj_upd_cnt = lv_upd_cnt.
    ls_res-obj_upd_det = lv_upd_det.

    " -----------------------------------------------------------------
    " 5. Determine Result Status & Message
    " -----------------------------------------------------------------
    IF lines( lt_matched_objs ) = 0.
      IF lv_enq_held = abap_true.
        CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
          EXPORTING
            activity_group = ls_role-agr_name
          EXCEPTIONS
            OTHERS         = 0.
      ENDIF.
      ls_res-status = gc_status_warn.
      ls_res-action = COND #( WHEN lv_basis_skipped > 0 THEN 'SKIPPED' ELSE 'NO-FIELD' ).
      IF lv_basis_skipped > 0.
        ls_res-message = |Protected { lv_basis_skipped } Basis/Security object(s) [{ lv_basis_det }] (no other objects contain '{ lv_flds_str }').|.
      ELSEIF lv_org_skipped IS NOT INITIAL.
        ls_res-message = |Skipped Org Level field(s) [{ lv_org_skipped }] (use Z_ROLE_03A_UPDATE_ORG instead).|.
      ELSE.
        ls_res-message = |No objects in role contain target field '{ lv_flds_str }'. Kept unchanged.|.
      ENDIF.
      APPEND ls_res TO gt_results.
      CONTINUE.
    ENDIF.

    SELECT SINGLE profile FROM agr_1016 INTO @ls_res-profile
      WHERE agr_name = @ls_role-agr_name.

    IF lv_role_modified = abap_false.
      IF lv_enq_held = abap_true.
        CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
          EXPORTING
            activity_group = ls_role-agr_name
          EXCEPTIONS
            OTHERS         = 0.
      ENDIF.
      IF lv_elig_cnt = 0.
        ls_res-status  = gc_status_warn.
        ls_res-action  = 'SKIPPED'.
        ls_res-message = |No TACTZ-eligible object(s) matched field '{ lv_flds_str }' (all skipped/protected).|.
        IF lv_tech_skipped > 0.
          ls_res-message = |{ ls_res-message } Preserved { lv_tech_skipped } TACTZ-incompatible object(s) [{ lv_tech_det }].|.
        ENDIF.
        IF lv_basis_skipped > 0.
          ls_res-message = |{ ls_res-message } Protected { lv_basis_skipped } Basis/Security object(s) [{ lv_basis_det }].|.
        ENDIF.
        IF lv_org_skipped IS NOT INITIAL.
          ls_res-message = |{ ls_res-message } Org Level field(s) [{ lv_org_skipped }] skipped.|.
        ENDIF.
        APPEND ls_res TO gt_results.
        CONTINUE.
      ENDIF.
      ls_res-status  = COND #( WHEN lv_tech_skipped > 0 OR lv_basis_skipped > 0 OR lv_org_skipped IS NOT INITIAL
                               THEN gc_status_warn ELSE gc_status_ok ).
      ls_res-action  = 'UP-TO-DATE'.
      ls_res-message = |All eligible object(s) with field '{ lv_flds_str }' already match target values.|.
      IF p_genprf = abap_true.
        DATA(lv_skip_m_utd) = abap_false.
        IF lv_is_master_role = abap_true.
          SELECT SINGLE @abap_true FROM agr_1252
            WHERE agr_name = @ls_role-agr_name AND low = @space AND high = @space
            INTO @lv_skip_m_utd.
        ENDIF.
        IF lv_skip_m_utd = abap_false.
          DATA lv_chk_noa TYPE char01.
          CLEAR: lv_chk_color, lv_chk_msg, lv_chk_noa.
          CALL FUNCTION 'PRGN_CHECK_PROFILE_STATUS'
            EXPORTING
              activity_group        = ls_role-agr_name
            IMPORTING
              message_text          = lv_chk_msg
              led_color             = lv_chk_color
              no_authorization_data = lv_chk_noa
            EXCEPTIONS
              OTHERS                = 1.
          IF lv_chk_noa = 'X'.
            ls_res-status  = gc_status_warn.
            ls_res-action  = 'NO-AUTH'.
            ls_res-message = |Field '{ lv_flds_str }' matched, but role has no active authorization data in SAP (profile skipped).|.
          ELSEIF lv_chk_color <> 'GREEN'.
            IF p_test = abap_true.
              ls_res-action  = 'SIMULATE'.
              ls_res-message = |[Simulated] Field '{ lv_flds_str }' matches; profile status is { lv_chk_color } - would { COND string( WHEN p_star = abap_true THEN 'fill open auths with ''*'' and ' ELSE '' ) }regenerate profile.|.
            ELSE.
              CLEAR lv_save_err.
              PERFORM check_prof_gen_auth USING ls_role-agr_name CHANGING lv_save_err.
              IF lv_save_err IS NOT INITIAL.
                ls_res-status  = gc_status_err.
                ls_res-action  = 'ERROR'.
                ls_res-message = lv_save_err.
              ELSE.
                PERFORM gen_and_check_role_profile USING    ls_role-agr_name
                                                   CHANGING lv_gen_subrc
                                                            lv_gen_err
                                                            ls_res-profile
                                                            lv_chk_color
                                                            lv_chk_msg.
                ls_res-action = 'UPDATED'.
                IF lv_chk_color = 'RED'.
                  ls_res-status  = gc_status_err.
                  ls_res-action  = 'WARNING'.
                  ls_res-message = |Field '{ lv_flds_str }' matched. Profile Red: { lv_gen_err } { lv_chk_msg }|.
                ELSEIF lv_gen_subrc <> 0 OR lv_gen_err IS NOT INITIAL.
                  ls_res-status  = gc_status_warn.
                  ls_res-action  = 'WARNING'.
                  ls_res-message = |Field '{ lv_flds_str }' matched. Profile warning: { lv_gen_err } { lv_chk_msg }|.
                ELSEIF lv_chk_color = 'GREEN'.
                  ls_res-status  = COND #( WHEN lv_tech_skipped > 0 OR lv_basis_skipped > 0 OR lv_org_skipped IS NOT INITIAL
                                           THEN gc_status_warn ELSE gc_status_ok ).
                  ls_res-message = |Field '{ lv_flds_str }' matched; regenerated Profile '{ ls_res-profile }' is GREEN.|.
                ELSE.
                  ls_res-status  = gc_status_warn.
                  ls_res-message = |Field '{ lv_flds_str }' matched. Profile status: { lv_chk_color } { lv_chk_msg }|.
                ENDIF.
              ENDIF.
            ENDIF.
          ENDIF.
        ENDIF.
      ENDIF.
      IF lv_tech_skipped > 0.
        ls_res-message = |{ ls_res-message } Preserved { lv_tech_skipped } TACTZ-incompatible object(s) [{ lv_tech_det }].|.
      ENDIF.
      IF lv_basis_skipped > 0.
        ls_res-message = |{ ls_res-message } Protected { lv_basis_skipped } Basis/Security object(s) [{ lv_basis_det }].|.
      ENDIF.
      IF lv_org_skipped IS NOT INITIAL.
        ls_res-message = |{ ls_res-message } Org Level field(s) [{ lv_org_skipped }] skipped.|.
      ENDIF.
      APPEND ls_res TO gt_results.
      CONTINUE.
    ENDIF.

    " -----------------------------------------------------------------
    " 6. Simulation Mode Handling
    " -----------------------------------------------------------------
    IF p_test = abap_true.
      ls_res-status  = gc_status_ok.
      ls_res-action  = 'SIMULATE'.
      ls_res-message = |[Simulated] { lv_upd_cnt } auth instance(s) across { lines( lt_seen_upd_objs ) } object(s) will be updated: { lv_vals_str }.|.
      IF lv_parent_chk IS NOT INITIAL.
        ls_res-message = |{ ls_res-message } [Note: Derived of { lv_parent_chk } - PFCG Adjust from Master will overwrite non-org changes].|.
      ENDIF.
      IF lv_tech_skipped > 0.
        ls_res-status  = gc_status_warn.
        ls_res-message = |{ ls_res-message } Preserved { lv_tech_skipped } TACTZ-incompatible object(s) [{ lv_tech_det }].|.
      ENDIF.
      IF lv_basis_skipped > 0.
        ls_res-status  = gc_status_warn.
        ls_res-message = |{ ls_res-message } Protected { lv_basis_skipped } Basis/Security object(s) [{ lv_basis_det }].|.
      ENDIF.
      IF lv_org_skipped IS NOT INITIAL.
        ls_res-status  = gc_status_warn.
        ls_res-message = |{ ls_res-message } Org Level field(s) [{ lv_org_skipped }] skipped.|.
      ENDIF.
      APPEND ls_res TO gt_results.
      CONTINUE.
    ENDIF.

    " -----------------------------------------------------------------
    " 7. Real Run: Pre-check Gen Auth -> Enqueue -> Save -> Timestamp -> Commit -> Dequeue -> Gen
    " -----------------------------------------------------------------
    " Skip profile generation on Master Role only when truly blank orgs exist (avoids false RED)
    DATA(lv_skip_m_gen) = abap_false.
    IF p_genprf = abap_true AND lv_is_master_role = abap_true.
      SELECT SINGLE @abap_true FROM agr_1252
        WHERE agr_name = @ls_role-agr_name AND low = @space AND high = @space
        INTO @lv_skip_m_gen.
    ENDIF.
    DATA(lv_eff_genprf) = COND abap_bool( WHEN p_genprf = abap_true AND lv_skip_m_gen = abap_false
                                          THEN abap_true ELSE abap_false ).

    CLEAR lv_save_err.
    IF lv_eff_genprf = abap_true.
      PERFORM check_prof_gen_auth USING ls_role-agr_name CHANGING lv_save_err.
    ENDIF.
    IF lv_save_err IS NOT INITIAL.
      IF lv_enq_held = abap_true.
        CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
          EXPORTING
            activity_group = ls_role-agr_name
          EXCEPTIONS
            OTHERS         = 0.
      ENDIF.
      ls_res-status  = gc_status_err.
      ls_res-action  = 'ERROR'.
      ls_res-message = lv_save_err.
      APPEND ls_res TO gt_results.
      CONTINUE.
    ENDIF.

    CALL FUNCTION 'PRGN_CLEAR_BUFFER'.

    CALL FUNCTION 'PRGN_1251_SAVE_FIELD_VALUES'
      EXPORTING
        activity_group = ls_role-agr_name
      TABLES
        field_values   = lt_pt1251
      EXCEPTIONS
        OTHERS         = 1.
    IF sy-subrc <> 0.
      lv_save_err = |PRGN_1251_SAVE_FIELD_VALUES failed (sy-subrc = { sy-subrc }).|.
    ENDIF.

    IF lv_save_err IS INITIAL AND lv_mod1250 = abap_true.
      CALL FUNCTION 'PRGN_1250_SAVE_AUTH_DATA'
        EXPORTING
          activity_group = ls_role-agr_name
        TABLES
          auth_data      = lt_pt1250
        EXCEPTIONS
          OTHERS         = 1.
      IF sy-subrc <> 0.
        lv_save_err = |PRGN_1250_SAVE_AUTH_DATA failed (sy-subrc = { sy-subrc }).|.
      ENDIF.
    ENDIF.

    IF lv_save_err IS INITIAL.
      CALL FUNCTION 'PRGN_SET_ACTGROUP_TIMESTAMP'
        EXPORTING
          activity_group = ls_role-agr_name
          no_commit      = 'X'
        EXCEPTIONS
          OTHERS         = 0.
      CALL FUNCTION 'PRGN_UPDATE_DATABASE'
        EXCEPTIONS
          OTHERS = 1.
      IF sy-subrc <> 0.
        lv_save_err = |PRGN_UPDATE_DATABASE failed (sy-subrc = { sy-subrc }).|.
      ENDIF.
    ENDIF.

    IF lv_save_err IS INITIAL.
      COMMIT WORK AND WAIT.
    ELSE.
      ROLLBACK WORK.
      CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
    ENDIF.

    CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
      EXPORTING
        activity_group = ls_role-agr_name
      EXCEPTIONS
        OTHERS         = 0.

    IF lv_save_err IS NOT INITIAL.
      ls_res-status  = gc_status_err.
      ls_res-action  = 'ERROR'.
      ls_res-message = lv_save_err.
      APPEND ls_res TO gt_results.
      CONTINUE.
    ENDIF.

    IF lv_eff_genprf = abap_true.
      PERFORM gen_and_check_role_profile USING    ls_role-agr_name
                                         CHANGING lv_gen_subrc
                                                  lv_gen_err
                                                  ls_res-profile
                                                  lv_chk_color
                                                  lv_chk_msg.

      IF lv_chk_color = 'RED'.
        ls_res-status  = gc_status_err.
        ls_res-action  = 'WARNING'.
        ls_res-message = |{ lv_upd_cnt } auth instance(s) updated. Profile Red: { lv_gen_err } { lv_chk_msg }|.
      ELSEIF lv_gen_subrc <> 0 OR lv_gen_err IS NOT INITIAL.
        ls_res-status  = gc_status_warn.
        ls_res-action  = 'WARNING'.
        ls_res-message = |{ lv_upd_cnt } auth instance(s) updated. Profile warning: { lv_gen_err } { lv_chk_msg }|.
      ELSEIF lv_chk_color = 'GREEN'.
        ls_res-status  = gc_status_ok.
        ls_res-action  = 'UPDATED'.
        ls_res-message = |{ lv_upd_cnt } auth instance(s) updated. Profile '{ ls_res-profile }' is GREEN.|.
      ELSEIF lv_chk_color = 'YELLOW'.
        ls_res-status  = gc_status_warn.
        ls_res-action  = 'UPDATED'.
        ls_res-message = |{ lv_upd_cnt } auth instance(s) updated. Profile Yellow: { lv_chk_msg }|.
      ELSE.
        ls_res-status  = gc_status_warn.
        ls_res-action  = 'UPDATED'.
        ls_res-message = |{ lv_upd_cnt } auth instance(s) updated. Profile status: { lv_chk_color } { lv_chk_msg }|.
      ENDIF.
    ELSE.
      ls_res-status  = gc_status_ok.
      ls_res-action  = 'UPDATED'.
      IF lv_skip_m_gen = abap_true AND p_genprf = abap_true.
        ls_res-message = |{ lv_upd_cnt } auth instance(s) updated on Master Role (blank orgs: profile generation skipped).|.
      ELSE.
        ls_res-message = |{ lv_upd_cnt } auth instance(s) updated in role. Profile regeneration skipped.|.
      ENDIF.
    ENDIF.

    IF lv_parent_chk IS NOT INITIAL.
      ls_res-message = |{ ls_res-message } [Note: Derived of { lv_parent_chk } - PFCG Adjust from Master will overwrite non-org changes].|.
    ENDIF.

    IF lv_tech_skipped > 0.
      IF ls_res-status = gc_status_ok.
        ls_res-status = gc_status_warn.
      ENDIF.
      ls_res-message = |{ ls_res-message } Preserved { lv_tech_skipped } TACTZ-incompatible object(s) [{ lv_tech_det }].|.
    ENDIF.

    IF lv_basis_skipped > 0.
      IF ls_res-status = gc_status_ok.
        ls_res-status = gc_status_warn.
      ENDIF.
      ls_res-message = |{ ls_res-message } Protected { lv_basis_skipped } Basis/Security object(s) [{ lv_basis_det }].|.
    ENDIF.

    IF lv_org_skipped IS NOT INITIAL.
      IF ls_res-status = gc_status_ok.
        ls_res-status = gc_status_warn.
      ENDIF.
      ls_res-message = |{ ls_res-message } Org Level field(s) [{ lv_org_skipped }] skipped.|.
    ENDIF.

    APPEND ls_res TO gt_results.
  ENDLOOP.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form check_act_s_user_val
*&---------------------------------------------------------------------*
FORM check_act_s_user_val USING    pv_object TYPE xuobject
                                   pv_field  TYPE xufield
                                   pv_low    TYPE clike
                                   pv_high   TYPE clike
                          CHANGING cv_abort  TYPE abap_bool
                                   cv_msg    TYPE string.
  DATA: lv_lo TYPE xuval,
        lv_hi TYPE xuval.

  CLEAR: cv_abort, cv_msg.
  lv_lo = COND xuval( WHEN pv_low = ''' ''' OR pv_low = '''''' THEN space ELSE pv_low ).
  lv_hi = COND xuval( WHEN pv_high = ''' ''' OR pv_high = '''''' THEN space ELSE pv_high ).

  AUTHORITY-CHECK OBJECT 'S_USER_VAL'
    ID 'OBJECT'     FIELD pv_object
    ID 'AUTH_FIELD' FIELD pv_field
    ID 'AUTH_VALUE' DUMMY.
  IF sy-subrc <> 0.
    cv_abort = abap_true.
    cv_msg   = |No authorization (S_USER_VAL) for { pv_object }-{ pv_field }.|.
    RETURN.
  ENDIF.
  IF ( pv_high IS NOT INITIAL AND lv_hi <> lv_lo ) OR lv_lo CA '*+'.
    AUTHORITY-CHECK OBJECT 'S_USER_VAL'
      ID 'OBJECT'     FIELD pv_object
      ID 'AUTH_FIELD' FIELD pv_field
      ID 'AUTH_VALUE' FIELD '*'.
    IF sy-subrc <> 0.
      cv_abort = abap_true.
      cv_msg   = |No authorization (S_USER_VAL '*') for interval/pattern { pv_object }-{ pv_field } [{ pv_low }-{ pv_high }].|.
      RETURN.
    ENDIF.
  ELSE.
    AUTHORITY-CHECK OBJECT 'S_USER_VAL'
      ID 'OBJECT'     FIELD pv_object
      ID 'AUTH_FIELD' FIELD pv_field
      ID 'AUTH_VALUE' FIELD lv_lo.
    IF sy-subrc <> 0.
      cv_abort = abap_true.
      cv_msg   = |No authorization (S_USER_VAL) for { pv_object }-{ pv_field } = '{ pv_low }'.|.
      RETURN.
    ENDIF.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form check_prof_gen_auth
*&---------------------------------------------------------------------*
FORM check_prof_gen_auth USING    iv_role TYPE agr_name
                         CHANGING ev_err  TYPE string.
  DATA: lt_profs TYPE STANDARD TABLE OF agr_1016-profile,
        lv_prof  TYPE agr_1016-profile.

  CLEAR ev_err.
  AUTHORITY-CHECK OBJECT 'S_USER_AGR'
    ID 'ACT_GROUP' FIELD iv_role
    ID 'ACTVT'     FIELD '64'.
  IF sy-subrc <> 0.
    ev_err = |No profile generation authorization for role '{ iv_role }' (S_USER_AGR, ACTVT 64).|.
    RETURN.
  ENDIF.

  SELECT profile FROM agr_1016 WHERE agr_name = @iv_role INTO TABLE @lt_profs.
  IF sy-subrc = 0 AND lt_profs IS NOT INITIAL.
    LOOP AT lt_profs INTO lv_prof.
      AUTHORITY-CHECK OBJECT 'S_USER_PRO'
        ID 'PROFILE' FIELD lv_prof
        ID 'ACTVT'   FIELD '02'.
      IF sy-subrc <> 0.
        AUTHORITY-CHECK OBJECT 'S_USER_PRO'
          ID 'PROFILE' FIELD lv_prof
          ID 'ACTVT'   FIELD '01'.
      ENDIF.
      IF sy-subrc <> 0.
        ev_err = |No authorization for profile '{ lv_prof }' on role '{ iv_role }' (S_USER_PRO).|.
        RETURN.
      ENDIF.
    ENDLOOP.
  ELSE.
    SELECT SINGLE profile FROM agr_prof INTO @lv_prof WHERE agr_name = @iv_role.
    IF sy-subrc = 0 AND lv_prof IS NOT INITIAL.
      AUTHORITY-CHECK OBJECT 'S_USER_PRO'
        ID 'PROFILE' FIELD lv_prof
        ID 'ACTVT'   FIELD '01'.
      IF sy-subrc <> 0.
        ev_err = |No authorization to create profile '{ lv_prof }' on role '{ iv_role }' (S_USER_PRO, ACTVT 01).|.
        RETURN.
      ENDIF.
    ELSE.
      AUTHORITY-CHECK OBJECT 'S_USER_PRO'
        ID 'PROFILE' DUMMY
        ID 'ACTVT'   FIELD '01'.
      IF sy-subrc <> 0.
        ev_err = |No profile creation authorization (S_USER_PRO, ACTVT 01) for role '{ iv_role }'.|.
        RETURN.
      ENDIF.
    ENDIF.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form gen_and_check_role_profile
*&---------------------------------------------------------------------*
FORM gen_and_check_role_profile USING    iv_role      TYPE agr_name
                                CHANGING ev_gen_subrc TYPE sy-subrc
                                         ev_gen_err   TYPE string
                                         ev_profile   TYPE xuprofile
                                         ev_chk_color TYPE char10
                                         ev_chk_msg   TYPE c.
  DATA: lt_bapiret TYPE STANDARD TABLE OF bapiret2.
  CLEAR: ev_gen_subrc, ev_gen_err, ev_profile, ev_chk_color, ev_chk_msg, lt_bapiret.

  " Acquire lock before SUPRN_DARK_MANIPULATE_PROFILE (matching SAP PRGN_AUTO_GENERATE_PROFILE_NEW)
  CALL FUNCTION 'PRGN_ACTIVITY_GROUP_ENQUEUE'
    EXPORTING
      activity_group          = iv_role
      chk_setting             = space
      no_dialog               = 'X'
    EXCEPTIONS
      foreign_lock            = 1
      system_error            = 2
      transport_check_problem = 3
      OTHERS                  = 4.
  IF sy-subrc <> 0.
    ev_gen_subrc = sy-subrc.
    ev_gen_err   = |Role '{ iv_role }' is locked or cannot be enqueued for profile generation (sy-subrc = { sy-subrc }).|.
    SELECT SINGLE profile FROM agr_1016 INTO @ev_profile
      WHERE agr_name = @iv_role.
    CALL FUNCTION 'PRGN_CHECK_PROFILE_STATUS'
      EXPORTING
        activity_group = iv_role
      IMPORTING
        message_text   = ev_chk_msg
        led_color      = ev_chk_color
      EXCEPTIONS
        OTHERS         = 1.
    RETURN.
  ENDIF.

  CALL FUNCTION 'SUPRN_DARK_MANIPULATE_PROFILE'
    EXPORTING
      activity_group        = iv_role
      fill_orgs_with_star   = space
      fill_fields_with_star = p_star
      no_dialog             = 'X'
      rebuild_auth_data     = space
      generate_profile      = 'X'
    IMPORTING
      return                = lt_bapiret
    EXCEPTIONS
      open_auths                     = 1
      no_auth_for_gen                = 2
      no_auths                       = 3
      too_many_auths                 = 4
      error_when_generating_profile  = 5
      no_auth_for_auth_maint         = 6
      no_auth_for_role_change        = 7
      no_auth_for_prof_creation      = 8
      error_message                  = 9
      OTHERS                         = 10.
  ev_gen_subrc = sy-subrc.

  LOOP AT lt_bapiret INTO DATA(ls_ret) WHERE type CA 'EAX'.
    IF ev_gen_err IS INITIAL.
      ev_gen_err = ls_ret-message.
    ELSE.
      ev_gen_err = |{ ev_gen_err }; { ls_ret-message }|.
    ENDIF.
  ENDLOOP.
  IF ev_gen_subrc <> 0 AND ev_gen_err IS INITIAL.
    IF sy-msgid IS NOT INITIAL.
      MESSAGE ID sy-msgid TYPE 'S' NUMBER sy-msgno
        WITH sy-msgv1 sy-msgv2 sy-msgv3 sy-msgv4 INTO ev_gen_err.
    ENDIF.
    IF ev_gen_err IS INITIAL.
      ev_gen_err = SWITCH #( ev_gen_subrc
        WHEN 1 THEN 'Open/unmaintained authorizations or org levels'
        WHEN 2 THEN 'Missing profile generation authorization (S_USER_PRO)'
        WHEN 3 THEN 'No authorization data found'
        WHEN 4 THEN 'Too many authorizations for profile'
        WHEN 6 THEN 'Missing authorization to fill open auth values with "*" (S_USER_VAL)'
        WHEN 7 THEN 'Missing role change authorization (S_USER_AGR)'
        WHEN 8 THEN 'Missing profile creation authorization (S_USER_PRO)'
        ELSE |Profile generation failed (sy-subrc = { ev_gen_subrc })| ).
    ENDIF.
  ENDIF.

  IF ev_gen_subrc = 0 AND ev_gen_err IS INITIAL.
    COMMIT WORK AND WAIT.
  ELSE.
    ROLLBACK WORK.
    CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
  ENDIF.

  CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
    EXPORTING
      activity_group = iv_role
    EXCEPTIONS
      OTHERS         = 0.

  " Safety net: force '*' on ALL remaining open non-org fields (incl. Manual 'U' & critical fields)
  IF p_star = abap_true AND ev_gen_subrc = 1.
    DATA: lv_sn_chg TYPE abap_bool,
          lv_sn_err TYPE string.
    CLEAR: lv_sn_chg, lv_sn_err.
    PERFORM fill_all_open_auth_fields USING    iv_role
                                      CHANGING lv_sn_chg lv_sn_err.
    IF lv_sn_chg = abap_true AND lv_sn_err IS INITIAL.
      CALL FUNCTION 'PRGN_ACTIVITY_GROUP_ENQUEUE'
        EXPORTING
          activity_group          = iv_role
          chk_setting             = space
          no_dialog               = 'X'
        EXCEPTIONS
          foreign_lock            = 1
          system_error            = 2
          transport_check_problem = 3
          OTHERS                  = 4.
      IF sy-subrc = 0.
        CLEAR: lt_bapiret, ev_gen_err.
        CALL FUNCTION 'SUPRN_DARK_MANIPULATE_PROFILE'
          EXPORTING
            activity_group        = iv_role
            fill_orgs_with_star   = space
            fill_fields_with_star = 'X'
            no_dialog             = 'X'
            rebuild_auth_data     = space
            generate_profile      = 'X'
          IMPORTING
            return                = lt_bapiret
          EXCEPTIONS
            open_auths                     = 1
            no_auth_for_gen                = 2
            no_auths                       = 3
            too_many_auths                 = 4
            error_when_generating_profile  = 5
            no_auth_for_auth_maint         = 6
            no_auth_for_role_change        = 7
            no_auth_for_prof_creation      = 8
            error_message                  = 9
            OTHERS                         = 10.
        ev_gen_subrc = sy-subrc.
        LOOP AT lt_bapiret INTO ls_ret WHERE type CA 'EAX'.
          ev_gen_err = COND #( WHEN ev_gen_err IS INITIAL THEN ls_ret-message
                               ELSE |{ ev_gen_err }; { ls_ret-message }| ).
        ENDLOOP.
        IF ev_gen_subrc = 0 AND ev_gen_err IS INITIAL.
          COMMIT WORK AND WAIT.
        ELSE.
          ROLLBACK WORK.
          CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
          IF ev_gen_err IS INITIAL.
            ev_gen_err = |Profile generation retry failed (sy-subrc = { ev_gen_subrc })|.
          ENDIF.
        ENDIF.
        CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
          EXPORTING
            activity_group = iv_role
          EXCEPTIONS
            OTHERS         = 0.
      ENDIF.
    ELSEIF lv_sn_err IS NOT INITIAL.
      ev_gen_err = |{ ev_gen_err }; { lv_sn_err }|.
    ENDIF.
  ENDIF.

  SELECT SINGLE profile FROM agr_1016 INTO @ev_profile
    WHERE agr_name = @iv_role.

  CALL FUNCTION 'PRGN_CHECK_PROFILE_STATUS'
    EXPORTING
      activity_group = iv_role
    IMPORTING
      message_text   = ev_chk_msg
      led_color      = ev_chk_color
    EXCEPTIONS
      OTHERS         = 1.
ENDFORM.

*----------------------------------------------------------------------*
* 8. ALV EVENT HANDLER DEFINITION & IMPLEMENTATION
*----------------------------------------------------------------------*
CLASS lcl_alv_event_handler DEFINITION.
  PUBLIC SECTION.
    CLASS-METHODS on_link_click FOR EVENT link_click OF cl_salv_events_table
      IMPORTING row column.
ENDCLASS.

CLASS lcl_alv_event_handler IMPLEMENTATION.
  METHOD on_link_click.
    READ TABLE gt_results INTO DATA(ls_row) INDEX row.
    IF sy-subrc = 0.
      TRY.
          IF column = 'AGR_NAME' AND ls_row-agr_name IS NOT INITIAL.
            SET PARAMETER ID 'AGR' FIELD ls_row-agr_name.
            CALL TRANSACTION 'PFCG' WITH AUTHORITY-CHECK AND SKIP FIRST SCREEN.
          ELSEIF column = 'PARENT_AGR' AND ls_row-parent_agr IS NOT INITIAL.
            SET PARAMETER ID 'AGR' FIELD ls_row-parent_agr.
            CALL TRANSACTION 'PFCG' WITH AUTHORITY-CHECK AND SKIP FIRST SCREEN.
          ENDIF.
        CATCH cx_sy_authorization_error.
          MESSAGE 'No authorization to open transaction PFCG.' TYPE 'S' DISPLAY LIKE 'E'.
      ENDTRY.
    ENDIF.
  ENDMETHOD.
ENDCLASS.

*&---------------------------------------------------------------------*
*& Form display_alv_results
*&---------------------------------------------------------------------*
FORM display_alv_results.
  DATA: lo_alv       TYPE REF TO cl_salv_table,
        lo_cols      TYPE REF TO cl_salv_columns_table,
        lo_col       TYPE REF TO cl_salv_column_table,
        lo_functions TYPE REF TO cl_salv_functions_list,
        lo_events    TYPE REF TO cl_salv_events_table.

  IF gt_results IS INITIAL.
    MESSAGE 'No roles were processed.' TYPE 'S' DISPLAY LIKE 'W'.
    RETURN.
  ENDIF.

  TRY.
      cl_salv_table=>factory(
        IMPORTING
          r_salv_table = lo_alv
        CHANGING
          t_table      = gt_results
      ).

      " Enable Standard ALV Functions
      lo_functions = lo_alv->get_functions( ).
      lo_functions->set_all( abap_true ).

      " Enable Zebra Striping
      DATA(lo_display) = lo_alv->get_display_settings( ).
      lo_display->set_striped_pattern( abap_true ).
      lo_display->set_list_header( 'Batch Role Activity Fields (ACTVT / PS_ACTVT) Update Results' ).

      " Format Columns
      lo_cols = lo_alv->get_columns( ).
      lo_cols->set_optimize( abap_true ).

      " Format Column: STATUS
      lo_col ?= lo_cols->get_column( 'STATUS' ).
      lo_col->set_short_text( 'Status' ).
      lo_col->set_medium_text( 'Status' ).
      lo_col->set_long_text( 'Execution Status' ).
      lo_col->set_alignment( if_salv_c_alignment=>centered ).

      " Format Column: ACTION
      lo_col ?= lo_cols->get_column( 'ACTION' ).
      lo_col->set_short_text( 'Action' ).
      lo_col->set_medium_text( 'Action' ).
      lo_col->set_long_text( 'Execution Action' ).

      " Format Column: AGR_NAME (Hotspot to PFCG)
      lo_col ?= lo_cols->get_column( 'AGR_NAME' ).
      lo_col->set_short_text( 'Role ID' ).
      lo_col->set_medium_text( 'Role Name' ).
      lo_col->set_long_text( 'Role Identifier' ).
      lo_col->set_cell_type( if_salv_c_cell_type=>hotspot ).

      " Format Column: ROLE_DESC
      lo_col ?= lo_cols->get_column( 'ROLE_DESC' ).
      lo_col->set_short_text( 'Role Desc' ).
      lo_col->set_medium_text( 'Role Description' ).
      lo_col->set_long_text( 'Role Description' ).

      " Format Column: PARENT_AGR (Hotspot to PFCG)
      lo_col ?= lo_cols->get_column( 'PARENT_AGR' ).
      lo_col->set_short_text( 'Parent' ).
      lo_col->set_medium_text( 'Parent Master Role' ).
      lo_col->set_long_text( 'Parent Master Role' ).
      lo_col->set_cell_type( if_salv_c_cell_type=>hotspot ).

      " Format Column: FILE_ITEM_CNT
      lo_col ?= lo_cols->get_column( 'FILE_ITEM_CNT' ).
      lo_col->set_short_text( 'File Items' ).
      lo_col->set_medium_text( 'File Items Cnt' ).
      lo_col->set_long_text( 'Activity Rows in File' ).
      lo_col->set_alignment( if_salv_c_alignment=>right ).

      " Format Column: FIELD_NAMES
      lo_col ?= lo_cols->get_column( 'FIELD_NAMES' ).
      lo_col->set_short_text( 'Field' ).
      lo_col->set_medium_text( 'Field Name' ).
      lo_col->set_long_text( 'Target Activity Field(s)' ).

      " Format Column: OBJ_SCAN_CNT
      lo_col ?= lo_cols->get_column( 'OBJ_SCAN_CNT' ).
      lo_col->set_short_text( 'Role Objs' ).
      lo_col->set_medium_text( 'Total Role Objects' ).
      lo_col->set_long_text( 'Total Objects in Role' ).
      lo_col->set_alignment( if_salv_c_alignment=>right ).

      " Format Column: OBJ_FLD_CNT
      lo_col ?= lo_cols->get_column( 'OBJ_FLD_CNT' ).
      lo_col->set_short_text( 'Objs w/Fld' ).
      lo_col->set_medium_text( 'Objects with Field' ).
      lo_col->set_long_text( 'Objects Containing Target Field' ).
      lo_col->set_alignment( if_salv_c_alignment=>right ).

      " Format Column: OBJ_UPD_CNT
      lo_col ?= lo_cols->get_column( 'OBJ_UPD_CNT' ).
      lo_col->set_short_text( 'Upd Auth' ).
      lo_col->set_medium_text( 'Updated Auths' ).
      lo_col->set_long_text( 'Auth Instances Updated' ).
      lo_col->set_alignment( if_salv_c_alignment=>right ).

      " Format Column: NEW_VAL_STR
      lo_col ?= lo_cols->get_column( 'NEW_VAL_STR' ).
      lo_col->set_short_text( 'New Values' ).
      lo_col->set_medium_text( 'New Activity Values' ).
      lo_col->set_long_text( 'Target Activity Values' ).

      " Format Column: OBJ_UPD_DET
      lo_col ?= lo_cols->get_column( 'OBJ_UPD_DET' ).
      lo_col->set_short_text( 'Upd Objs' ).
      lo_col->set_medium_text( 'Updated Objects' ).
      lo_col->set_long_text( 'Summary of Updated Objects' ).

      " Format Column: PROFILE
      lo_col ?= lo_cols->get_column( 'PROFILE' ).
      lo_col->set_short_text( 'Profile' ).
      lo_col->set_medium_text( 'Auth Profile' ).
      lo_col->set_long_text( 'Generated Profile Name' ).

      " Format Column: MESSAGE
      lo_col ?= lo_cols->get_column( 'MESSAGE' ).
      lo_col->set_short_text( 'Log Msg' ).
      lo_col->set_medium_text( 'Status Message' ).
      lo_col->set_long_text( 'Execution Message / Details' ).

      " Register Hotspot Event Handler
      lo_events = lo_alv->get_event( ).
      SET HANDLER lcl_alv_event_handler=>on_link_click FOR lo_events.

      " Display ALV Grid
      lo_alv->display( ).

    CATCH cx_salv_msg cx_salv_not_found INTO DATA(lx_salv_err).
      MESSAGE lx_salv_err->get_text( ) TYPE 'E'.
  ENDTRY.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form fill_all_open_auth_fields
*&---------------------------------------------------------------------*
FORM fill_all_open_auth_fields USING    iv_role    TYPE agr_name
                               CHANGING ev_changed TYPE abap_bool
                                        ev_err     TYPE string.
  TYPES: BEGIN OF ty_fn_oa,
           object TYPE xuobject,
           auth   TYPE xuauth,
         END OF ty_fn_oa,
         BEGIN OF ty_fn_oaf,
           object TYPE xuobject,
           auth   TYPE xuauth,
           field  TYPE xufield,
         END OF ty_fn_oaf.

  DATA: lt_50    TYPE STANDARD TABLE OF pt1250,
        lt_51    TYPE STANDARD TABLE OF pt1251,
        lt_c51   TYPE STANDARD TABLE OF pt1251,
        lt_act   TYPE HASHED TABLE OF ty_fn_oa  WITH UNIQUE KEY object auth,
        lt_mod   TYPE HASHED TABLE OF ty_fn_oa  WITH UNIQUE KEY object auth,
        lt_mnt   TYPE HASHED TABLE OF ty_fn_oaf WITH UNIQUE KEY object auth field,
        lt_fil   TYPE HASHED TABLE OF ty_fn_oaf WITH UNIQUE KEY object auth field,
        lt_tf    TYPE STANDARD TABLE OF xufield,
        lv_mod50 TYPE abap_bool.

  CLEAR: ev_changed, ev_err.

  IF gt_usorg_map IS INITIAL.
    SELECT * FROM usorg INTO TABLE @gt_usorg_map.
  ENDIF.

  CALL FUNCTION 'PRGN_ACTIVITY_GROUP_ENQUEUE'
    EXPORTING
      activity_group          = iv_role
      chk_setting             = space
      no_dialog               = 'X'
    EXCEPTIONS
      foreign_lock            = 1
      system_error            = 2
      transport_check_problem = 3
      OTHERS                  = 4.
  IF sy-subrc <> 0.
    ev_err = |Enqueue failed during open-field fill (rc={ sy-subrc })|.
    RETURN.
  ENDIF.

  CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
  CALL FUNCTION 'PRGN_1250_READ_AUTH_DATA'
    EXPORTING
      activity_group = iv_role
      no_texts       = 'X'
    TABLES
      auth_data      = lt_50
    EXCEPTIONS
      no_data_available = 1
      OTHERS            = 2.
  IF sy-subrc <> 0 OR lt_50 IS INITIAL.
    CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
      EXPORTING activity_group = iv_role EXCEPTIONS OTHERS = 0.
    RETURN.
  ENDIF.

  CALL FUNCTION 'PRGN_1251_READ_FIELD_VALUES'
    EXPORTING
      activity_group = iv_role
    TABLES
      field_values   = lt_51
    EXCEPTIONS
      no_data_available = 1
      OTHERS            = 2.
  IF sy-subrc = 2.
    CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
      EXPORTING activity_group = iv_role EXCEPTIONS OTHERS = 0.
    RETURN.
  ENDIF.

  LOOP AT lt_50 INTO DATA(ls_50a) WHERE deleted = space AND copied <> 'I'.
    INSERT VALUE ty_fn_oa( object = ls_50a-object auth = ls_50a-auth ) INTO TABLE lt_act.
  ENDLOOP.

  LOOP AT lt_51 INTO DATA(ls_51m) WHERE deleted = space AND copied <> 'I'.
    IF NOT line_exists( lt_act[ object = ls_51m-object auth = ls_51m-auth ] ).
      CONTINUE.
    ENDIF.
    IF ( ls_51m-low IS NOT INITIAL AND ls_51m-low <> '$' AND ls_51m-low <> '-1' )
       OR ls_51m-high IS NOT INITIAL.
      INSERT VALUE ty_fn_oaf( object = ls_51m-object auth = ls_51m-auth field = ls_51m-field )
        INTO TABLE lt_mnt.
    ENDIF.
  ENDLOOP.

  LOOP AT lt_51 INTO DATA(ls_51f).
    IF ls_51f-deleted = space AND ls_51f-copied <> 'I'
       AND ( ls_51f-low IS INITIAL OR ls_51f-low = '$' OR ls_51f-low = '-1' )
       AND ls_51f-high IS INITIAL
       AND line_exists( lt_act[ object = ls_51f-object auth = ls_51f-auth ] )
       AND NOT line_exists( gt_usorg_map[ field = ls_51f-field ] )
       AND NOT ( ls_51f-object = 'S_RFCACL'
                 AND ( ls_51f-field = 'RFC_SYSID' OR ls_51f-field = 'RFC_CLIENT' OR ls_51f-field = 'RFC_USER' ) ).
      IF line_exists( lt_mnt[ object = ls_51f-object auth = ls_51f-auth field = ls_51f-field ] )
         OR line_exists( lt_fil[ object = ls_51f-object auth = ls_51f-auth field = ls_51f-field ] ).
        ev_changed = abap_true.
        CONTINUE.
      ENDIF.
      IF ls_51f-object = 'S_TCODE' AND ls_51f-field = 'TCD'.
        AUTHORITY-CHECK OBJECT 'S_USER_TCD' ID 'TCD' FIELD '*'.
        IF sy-subrc <> 0.
          ev_err = 'Missing S_USER_TCD "*" for open S_TCODE'.
          EXIT.
        ENDIF.
      ENDIF.
      AUTHORITY-CHECK OBJECT 'S_USER_VAL'
        ID 'OBJECT'     FIELD ls_51f-object
        ID 'AUTH_FIELD' FIELD ls_51f-field
        ID 'AUTH_VALUE' FIELD '*'.
      IF sy-subrc <> 0.
        ev_err = |Missing S_USER_VAL "*" for { ls_51f-object }/{ ls_51f-field }|.
        EXIT.
      ENDIF.
      ls_51f-low  = '*'.
      ls_51f-high = space.
      ls_51f-neu  = 'O'.
      IF ls_51f-modified = 'S' OR ls_51f-modified IS INITIAL.
        ls_51f-modified = 'G'.
        INSERT VALUE ty_fn_oa( object = ls_51f-object auth = ls_51f-auth ) INTO TABLE lt_mod.
      ENDIF.
      INSERT VALUE ty_fn_oaf( object = ls_51f-object auth = ls_51f-auth field = ls_51f-field )
        INTO TABLE lt_fil.
      ev_changed = abap_true.
    ENDIF.
    APPEND ls_51f TO lt_c51.
  ENDLOOP.

  IF ev_err IS INITIAL AND lt_act IS NOT INITIAL.
    SELECT objct, fiel1, fiel2, fiel3, fiel4, fiel5, fiel6, fiel7, fiel8, fiel9, fiel0
      FROM tobj FOR ALL ENTRIES IN @lt_50 WHERE objct = @lt_50-object INTO TABLE @DATA(lt_tb).
    LOOP AT lt_50 INTO DATA(ls_50t) WHERE deleted = space AND copied <> 'I'.
      READ TABLE lt_tb INTO DATA(ls_tb) WITH KEY objct = ls_50t-object.
      IF sy-subrc <> 0. CONTINUE. ENDIF.
      CLEAR lt_tf.
      IF ls_tb-fiel1 IS NOT INITIAL. APPEND ls_tb-fiel1 TO lt_tf. ENDIF.
      IF ls_tb-fiel2 IS NOT INITIAL. APPEND ls_tb-fiel2 TO lt_tf. ENDIF.
      IF ls_tb-fiel3 IS NOT INITIAL. APPEND ls_tb-fiel3 TO lt_tf. ENDIF.
      IF ls_tb-fiel4 IS NOT INITIAL. APPEND ls_tb-fiel4 TO lt_tf. ENDIF.
      IF ls_tb-fiel5 IS NOT INITIAL. APPEND ls_tb-fiel5 TO lt_tf. ENDIF.
      IF ls_tb-fiel6 IS NOT INITIAL. APPEND ls_tb-fiel6 TO lt_tf. ENDIF.
      IF ls_tb-fiel7 IS NOT INITIAL. APPEND ls_tb-fiel7 TO lt_tf. ENDIF.
      IF ls_tb-fiel8 IS NOT INITIAL. APPEND ls_tb-fiel8 TO lt_tf. ENDIF.
      IF ls_tb-fiel9 IS NOT INITIAL. APPEND ls_tb-fiel9 TO lt_tf. ENDIF.
      IF ls_tb-fiel0 IS NOT INITIAL. APPEND ls_tb-fiel0 TO lt_tf. ENDIF.
      LOOP AT lt_tf INTO DATA(lv_tf).
        IF line_exists( lt_mnt[ object = ls_50t-object auth = ls_50t-auth field = lv_tf ] )
           OR line_exists( lt_fil[ object = ls_50t-object auth = ls_50t-auth field = lv_tf ] ).
          CONTINUE.
        ENDIF.
        READ TABLE gt_usorg_map INTO DATA(ls_uo_f) WITH TABLE KEY field = lv_tf.
        IF sy-subrc = 0.
          APPEND VALUE pt1251(
            object   = ls_50t-object
            auth     = ls_50t-auth
            variant  = ' '
            field    = lv_tf
            low      = ls_uo_f-varbl
            high     = space
            modified = 'S'
            neu      = 'O' ) TO lt_c51.
          INSERT VALUE ty_fn_oaf( object = ls_50t-object auth = ls_50t-auth field = lv_tf ) INTO TABLE lt_fil.
          ev_changed = abap_true.
          CONTINUE.
        ENDIF.
        IF ls_50t-object = 'S_RFCACL'
           AND ( lv_tf = 'RFC_SYSID' OR lv_tf = 'RFC_CLIENT' OR lv_tf = 'RFC_USER' ).
          CONTINUE.
        ENDIF.
        IF ls_50t-object = 'S_TCODE' AND lv_tf = 'TCD'.
          AUTHORITY-CHECK OBJECT 'S_USER_TCD' ID 'TCD' FIELD '*'.
          IF sy-subrc <> 0.
            ev_err = 'Missing S_USER_TCD "*" for open S_TCODE'.
            EXIT.
          ENDIF.
        ENDIF.
        AUTHORITY-CHECK OBJECT 'S_USER_VAL'
          ID 'OBJECT'     FIELD ls_50t-object
          ID 'AUTH_FIELD' FIELD lv_tf
          ID 'AUTH_VALUE' FIELD '*'.
        IF sy-subrc <> 0.
          ev_err = |Missing S_USER_VAL "*" for { ls_50t-object }/{ lv_tf }|.
          EXIT.
        ENDIF.
        APPEND VALUE pt1251(
          object   = ls_50t-object
          auth     = ls_50t-auth
          variant  = ' '
          field    = lv_tf
          low      = '*'
          high     = space
          modified = COND char01( WHEN ls_50t-modified = 'U' THEN 'U' WHEN ls_50t-modified = 'M' THEN 'M' ELSE 'G' )
          neu      = 'O' ) TO lt_c51.
        IF ls_50t-modified = 'S' OR ls_50t-modified IS INITIAL.
          INSERT VALUE ty_fn_oa( object = ls_50t-object auth = ls_50t-auth ) INTO TABLE lt_mod.
        ENDIF.
        INSERT VALUE ty_fn_oaf( object = ls_50t-object auth = ls_50t-auth field = lv_tf ) INTO TABLE lt_fil.
        ev_changed = abap_true.
      ENDLOOP.
      IF ev_err IS NOT INITIAL. EXIT. ENDIF.
    ENDLOOP.
  ENDIF.

  IF ev_err IS INITIAL AND ev_changed = abap_true.
    lt_51 = lt_c51.
    LOOP AT lt_50 ASSIGNING FIELD-SYMBOL(<ls_50u>)
      WHERE deleted = space AND copied <> 'I' AND ( modified = 'S' OR modified IS INITIAL ).
      IF line_exists( lt_mod[ object = <ls_50u>-object auth = <ls_50u>-auth ] ).
        <ls_50u>-modified = 'G'.
        <ls_50u>-neu      = 'O'.
        lv_mod50          = abap_true.
      ENDIF.
    ENDLOOP.
    CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
    CALL FUNCTION 'PRGN_1251_SAVE_FIELD_VALUES'
      EXPORTING activity_group = iv_role TABLES field_values = lt_51 EXCEPTIONS OTHERS = 1.
    IF sy-subrc <> 0.
      ev_err = 'PRGN_1251_SAVE_FIELD_VALUES failed during open-field fill'.
    ENDIF.
    IF ev_err IS INITIAL AND lv_mod50 = abap_true.
      CALL FUNCTION 'PRGN_1250_SAVE_AUTH_DATA'
        EXPORTING activity_group = iv_role TABLES auth_data = lt_50 EXCEPTIONS OTHERS = 1.
      IF sy-subrc <> 0.
        ev_err = 'PRGN_1250_SAVE_AUTH_DATA failed during open-field fill'.
      ENDIF.
    ENDIF.
    IF ev_err IS INITIAL.
      CALL FUNCTION 'PRGN_SET_ACTGROUP_TIMESTAMP'
        EXPORTING activity_group = iv_role no_commit = 'X' EXCEPTIONS OTHERS = 0.
      CALL FUNCTION 'PRGN_UPDATE_DATABASE' EXCEPTIONS OTHERS = 1.
      IF sy-subrc <> 0.
        ev_err = 'PRGN_UPDATE_DATABASE failed during open-field fill'.
      ENDIF.
    ENDIF.
    IF ev_err IS INITIAL.
      COMMIT WORK AND WAIT.
    ELSE.
      ROLLBACK WORK.
      CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
    ENDIF.
  ENDIF.

  CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
    EXPORTING activity_group = iv_role EXCEPTIONS OTHERS = 0.
ENDFORM.
