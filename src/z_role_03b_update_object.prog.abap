*&---------------------------------------------------------------------*
*& Report Z_ROLE_03B_UPDATE_OBJECT
*&---------------------------------------------------------------------*
*& Purpose: Batch Update Authorization Objects & Fields for PFCG Roles
*& Description:
*&   Reads a CSV (.csv) file containing Authorization Object & Field
*&   values for roles (Role Name, Object-Field, Value).
*&   Strictly validates whether each authorization object and field
*&   actually exists in the role before updating. Does NOT insert or inject
*&   unauthorized/foreign objects from the CSV into the role.
*&   Updates table AGR_1251, regenerates authorization profiles,
*&   and displays detailed results with hotspot links in an interactive ALV grid.
*&
*& File format (CSV .csv):
*&   Col 1: Role Name        (e.g., Z_FI_PERIOD_CONTROL_1000)
*&   Col 2: Object-Field     (e.g., K_CSKS-KOSTL, F_FAGL_SEG-SEGMENT)
*&   Col 3: Value-Low        (e.g., 00000000, 1000*, *)
*&   Col 4: Value-High       (e.g., 00000080, optional)
*&   Col 5: Auth Instance    (optional AGR_1251-AUTH, e.g., T-XX12345600)
*&
*& Instance handling (an object can have several authorization
*& instances in a role):
*&   - Col 5 filled  -> update exactly that instance.
*&   - Col 5 blank   -> combine existing role values & CSV values safely:
*&     protect concrete SU24 ('S') instances when non-SU24/open ones
*&     exist, avoid widening open '*' display instances on Append, and
*&     run lossless consolidation (subsumption + single-field merge)
*&     soft-deleting redundant instances (DELETED = 'X').
*&
*& Author: Antigravity AI (SAP Basis Engineering)
*& Package: $TMP (Local Object) or Custom Package
*&---------------------------------------------------------------------*
REPORT z_role_03b_update_object.

*----------------------------------------------------------------------*
* 1. TYPES & DATA DEFINITIONS
*----------------------------------------------------------------------*
TYPES: BEGIN OF ty_raw_row,
         col1 TYPE string,
         col2 TYPE string,
         col3 TYPE string,
         col4 TYPE string,
         col5 TYPE string,
       END OF ty_raw_row.

TYPES: BEGIN OF ty_role_entry,
         agr_name TYPE agr_name,
         item_cnt TYPE i,
       END OF ty_role_entry.

TYPES: BEGIN OF ty_role_auth,
         agr_name TYPE agr_name,
         object   TYPE xuobject,
         field    TYPE xufield,
         val_low  TYPE xuval,
         val_high TYPE xuval,
         auth     TYPE xuauth,    " Optional explicit instance (CSV col 5); blank = auto-combine
       END OF ty_role_auth,
       ty_t_pt1250    TYPE STANDARD TABLE OF pt1250,
       ty_t_pt1251    TYPE STANDARD TABLE OF pt1251,
       ty_t_role_auth TYPE STANDARD TABLE OF ty_role_auth.

TYPES: BEGIN OF ty_obj_fld,
         object TYPE xuobject,
         field  TYPE xufield,
         auth   TYPE xuauth,
       END OF ty_obj_fld,
       ty_t_obj_fld TYPE STANDARD TABLE OF ty_obj_fld WITH DEFAULT KEY.

TYPES: BEGIN OF ty_val_pair,
         low  TYPE xuval,
         high TYPE xuval,
       END OF ty_val_pair,
       ty_t_val_pair TYPE STANDARD TABLE OF ty_val_pair WITH DEFAULT KEY.

TYPES: BEGIN OF ty_inst_fld,
         field      TYPE xufield,
         vals       TYPE ty_t_val_pair,
         orig_vals  TYPE ty_t_val_pair,
         is_su24    TYPE abap_bool,
         is_open    TYPE abap_bool,
         has_u      TYPE abap_bool,
         overrode_s TYPE abap_bool,
         orig_neu   TYPE char1,
         changed    TYPE abap_bool,
       END OF ty_inst_fld,
       ty_t_inst_fld TYPE STANDARD TABLE OF ty_inst_fld WITH DEFAULT KEY.

TYPES: BEGIN OF ty_obj_inst,
         auth        TYPE xuauth,
         variant     TYPE pt1250-variant,
         orig_mod    TYPE char1,
         orig_neu    TYPE char1,
         atext       TYPE pt1250-atext,
         fields      TYPE ty_t_inst_fld,
         is_new      TYPE abap_bool,
         soft_del    TYPE abap_bool,
         merged_into TYPE xuauth,
         touched     TYPE abap_bool,
       END OF ty_obj_inst,
       ty_t_obj_inst TYPE STANDARD TABLE OF ty_obj_inst WITH DEFAULT KEY.

TYPES: BEGIN OF ty_csv_fld_vals,
         field TYPE xufield,
         vals  TYPE ty_t_val_pair,
       END OF ty_csv_fld_vals,
       ty_t_csv_fld_vals TYPE STANDARD TABLE OF ty_csv_fld_vals WITH DEFAULT KEY.

TYPES: BEGIN OF ty_invalid_item,
         agr_name TYPE string,
         item     TYPE string,
         reason   TYPE string,
       END OF ty_invalid_item.

TYPES: BEGIN OF ty_alv_result,
         status        TYPE char12,    " Status Icon: @08@ [OK], @09@ [WARN], @0A@ [ERR]
         action        TYPE char12,    " Action: UPDATED / UP-TO-DATE / SIMULATE / ERROR
         agr_name      TYPE agr_name,  " Role ID (Hotspot to PFCG)
         role_desc     TYPE agr_title, " Role Description
         parent_agr    TYPE agr_name,  " Parent Master Role (Hotspot to PFCG)
         auth_file_cnt TYPE i,         " Number of Object-Fields in input file
         auth_upd_cnt  TYPE i,         " Number of Authorization Fields updated
         auth_skip_cnt TYPE i,         " Number of Object-Fields skipped (not in role)
         auth_upd_det  TYPE string,    " Summary of updated Object-Fields
         auth_skip_det TYPE string,    " Summary of skipped Object-Fields
         profile       TYPE xuprofile, " Generated Profile Name
         message       TYPE string,    " Status Message / Execution Log
       END OF ty_alv_result.

CONSTANTS: gc_status_ok   TYPE char12 VALUE '@08@ [OK]',
           gc_status_warn TYPE char12 VALUE '@09@ [WARN]',
           gc_status_err  TYPE char12 VALUE '@0A@ [ERR]'.

DATA: gt_raw_rows        TYPE STANDARD TABLE OF ty_raw_row,
      gt_roles           TYPE STANDARD TABLE OF ty_role_entry,
      gt_role_auths      TYPE SORTED TABLE OF ty_role_auth
                           WITH NON-UNIQUE KEY agr_name object field,
      gt_results         TYPE STANDARD TABLE OF ty_alv_result,
      gt_usorg_map       TYPE SORTED TABLE OF usorg WITH NON-UNIQUE KEY field,
      gt_tactz           TYPE SORTED TABLE OF tactz WITH NON-UNIQUE KEY brobj actvt,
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
  b_tit1 = 'Input CSV File (.csv)'(b01).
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
  PERFORM process_object_update.
  PERFORM display_alv_results.

*&---------------------------------------------------------------------*
*& Form load_usorg_mapping
*&---------------------------------------------------------------------*
FORM load_usorg_mapping.
  CLEAR: gt_usorg_map, gt_tactz.
  SELECT * FROM usorg INTO TABLE @gt_usorg_map.
  SELECT * FROM tactz INTO TABLE @gt_tactz.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form f4_file_open
*&---------------------------------------------------------------------*
FORM f4_file_open CHANGING cv_file TYPE localfile.
  DATA: lt_file_table TYPE filetable,
        lv_rc         TYPE i.

  cl_gui_frontend_services=>file_open_dialog(
    EXPORTING
      window_title            = 'Select Role Auth Objects CSV File'
      file_filter             = 'Role Auth Objects CSV (*03b_Auth*.csv)|*03b_Auth*.csv|CSV Files (*.csv)|*.csv|All Files (*.*)|*.*'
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
    MESSAGE |Invalid file '{ lv_fname }'. Expected CSV file (*_03b_Auth_Objects_converted.csv).| TYPE 'E'.
  ENDIF.

  IF NOT ( lv_up CS '03B_AUTH' OR lv_up CS '03B_OBJECT' OR lv_up CS 'AUTH_OBJECT' OR lv_up CS '_OBJECT' )
     OR lv_up CS '01_MASTER' OR lv_up CS '02_DERIVE' OR lv_up CS '03A_ORG'
     OR lv_up CS '03C_ACTIVITY' OR lv_up CS '04_COMPOSITE'
     OR lv_up CS '01_CREATE' OR lv_up CS '02_ASSIGN' OR lv_up = 'OBJECT_LEVELS.CSV'.
    MESSAGE |Invalid file '{ lv_fname }' for Z_ROLE_03B_UPDATE_OBJECT. Expected '*_03b_Auth_Objects_converted.csv'.| TYPE 'E'.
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
                           CHANGING ls_raw-col1 ls_raw-col2 ls_raw-col3 ls_raw-col4 ls_raw-col5.

    " Validate & skip header row (avoid rejecting real data like M_BEST_EKO-EKORG or Z_FI_GL_MASTER_*)
    DATA(lv_c1_up) = to_upper( ls_raw-col1 ).
    DATA(lv_c2_up) = to_upper( ls_raw-col2 ).
    IF lv_line_idx = 1.
      IF lv_c2_up = 'ORG_LEVEL' OR lv_c2_up = 'ORG LEVEL VARIABLE' OR lv_c2_up = 'ORG_LEVEL_VARIABLE'
         OR lv_c2_up = 'FIELD' OR lv_c2_up = 'ACTIVITY'
         OR lv_c2_up = 'ROLE DESCRIPTION' OR lv_c2_up = 'DERIVED ROLE'
         OR lv_c2_up = 'DERIVED ROLE DESCRIPTION' OR lv_c2_up = 'COMPOSITE ROLE DESCRIPTION'
         OR lv_c1_up = 'MASTER ROLE' OR lv_c1_up = 'MASTER_ROLE'
         OR lv_c1_up = 'COMPOSITE ROLE' OR lv_c1_up = 'COMPOSITE ROLE NAME'
         OR lv_c1_up = 'USERNAME' OR lv_c1_up = 'USER NAME'.
        MESSAGE 'Invalid CSV header for Z_ROLE_03B_UPDATE_OBJECT. Expected: Role, object-field, value-low, value-high.' TYPE 'E'.
      ENDIF.
      IF ( lv_c1_up = 'ROLE' OR lv_c1_up = 'ROLE NAME' OR lv_c1_up = 'ROLE_NAME' )
         AND lv_c2_up CS 'OBJECT'.
        CONTINUE.
      ENDIF.
    ENDIF.
    IF lv_c1_up = 'ROLE' OR lv_c1_up = 'ROLE NAME' OR lv_c1_up = 'ROLE_NAME'
       OR lv_c2_up = 'OBJECT-FIELD' OR lv_c2_up = 'OBJECT_FIELD'.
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
                             ev_col4  TYPE string
                             ev_col5  TYPE string.
  DATA: lt_tokens TYPE STANDARD TABLE OF string,
        lv_len    TYPE i,
        lv_in_q   TYPE abap_bool VALUE abap_false,
        lv_cur    TYPE string,
        lv_char   TYPE string,
        lv_next   TYPE string,
        lv_idx    TYPE i,
        lv_delim  TYPE c LENGTH 1.

  CLEAR: ev_col1, ev_col2, ev_col3, ev_col4, ev_col5.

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
  IF lines( lt_tokens ) >= 5.
    ev_col5 = lt_tokens[ 5 ].
    ev_col5 = to_upper( condense( ev_col5 ) ).
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form aggregate_input_data
*&---------------------------------------------------------------------*
FORM aggregate_input_data.
  DATA: lv_role_raw     TYPE string,
        lv_role         TYPE agr_name,
        lv_obj_fld      TYPE string,
        lv_obj_str      TYPE string,
        lv_fld_str      TYPE string,
        lv_object       TYPE xuobject,
        lv_field        TYPE xufield,
        lv_low_str      TYPE string,
        lv_high_str     TYPE string,
        lv_low          TYPE xuval,
        lv_high         TYPE xuval,
        lv_vnr_8        TYPE c LENGTH 8,
        lv_alpha_obj_10 TYPE c LENGTH 10,
        lv_auth_str     TYPE string,
        lv_auth_in      TYPE xuauth,
        ls_role_ent     TYPE ty_role_entry.

  CLEAR: gt_roles, gt_role_auths, gt_oversized_roles, gt_invalid_items.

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
    lv_obj_fld  = to_upper( condense( ls_raw-col2 ) ).
    lv_low_str  = condense( ls_raw-col3 ).
    lv_high_str = condense( ls_raw-col4 ).

    IF lv_obj_fld IS INITIAL.
      CONTINUE.
    ENDIF.

    " Parse OBJECT-FIELD on STRING first so >10-char typos or malformed rows never fail silently
    CLEAR: lv_obj_str, lv_fld_str, lv_object, lv_field.
    IF lv_obj_fld CS '-'.
      SPLIT lv_obj_fld AT '-' INTO lv_obj_str lv_fld_str.
      lv_obj_str = condense( lv_obj_str ).
      lv_fld_str = condense( lv_fld_str ).
    ELSE.
      READ TABLE gt_invalid_items WITH KEY agr_name = lv_role_raw item = lv_obj_fld TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        APPEND VALUE ty_invalid_item(
          agr_name = lv_role_raw
          item     = lv_obj_fld
          reason   = |Malformed Object-Field '{ lv_obj_fld }' (missing '-' separator). Skipped.|
        ) TO gt_invalid_items.
      ENDIF.
      CONTINUE.
    ENDIF.

    IF lv_obj_str IS INITIAL OR lv_fld_str IS INITIAL.
      READ TABLE gt_invalid_items WITH KEY agr_name = lv_role_raw item = lv_obj_fld TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        APPEND VALUE ty_invalid_item(
          agr_name = lv_role_raw
          item     = lv_obj_fld
          reason   = |Malformed Object-Field '{ lv_obj_fld }' (empty object or field). Skipped.|
        ) TO gt_invalid_items.
      ENDIF.
      CONTINUE.
    ENDIF.
    IF strlen( lv_obj_str ) > 10 OR strlen( lv_fld_str ) > 10.
      READ TABLE gt_invalid_items WITH KEY agr_name = lv_role_raw item = lv_obj_fld TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        APPEND VALUE ty_invalid_item(
          agr_name = lv_role_raw
          item     = lv_obj_fld
          reason   = |Object or field name exceeds SAP 10-character limit: '{ lv_obj_fld }'. Skipped.|
        ) TO gt_invalid_items.
      ENDIF.
      CONTINUE.
    ENDIF.
    lv_object = lv_obj_str.
    lv_field  = lv_fld_str.

    " Preserve valid empty/space value ' ' or strip Excel formula wrapping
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

    " Parse range (LOW - HIGH) if col4 is empty (do NOT split on ':' which breaks paths/URLs/times)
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

    " Skip genuinely blank CSV value rows (avoid wiping existing values in Sync mode)
    IF lv_low_str IS INITIAL AND lv_high_str IS INITIAL.
      CONTINUE.
    ENDIF.

    " Strict ACTVT / PS_ACTVT normalization & length validation
    DATA(lv_act_inv_rsn) = ``.
    IF lv_field = 'ACTVT' OR lv_field = 'PS_ACTVT'.
      IF lv_low_str <> ''' '''.
        lv_low_str = to_upper( lv_low_str ).
        IF strlen( lv_low_str ) = 1 AND lv_low_str CO '0123456789'.
          lv_low_str = |0{ lv_low_str }|.
        ENDIF.
      ENDIF.
      IF lv_high_str IS NOT INITIAL AND lv_high_str <> ''' '''.
        lv_high_str = to_upper( lv_high_str ).
        IF strlen( lv_high_str ) = 1 AND lv_high_str CO '0123456789'.
          lv_high_str = |0{ lv_high_str }|.
        ENDIF.
      ENDIF.
      IF ( lv_low_str <> ''' ''' AND strlen( lv_low_str ) > 2 )
         OR ( lv_high_str IS NOT INITIAL AND lv_high_str <> ''' ''' AND strlen( lv_high_str ) > 2 ).
        lv_act_inv_rsn = |{ lv_field } value exceeds 2 characters for '{ lv_obj_fld }'. Skipped.|.
      ENDIF.
    ENDIF.
    IF lv_act_inv_rsn IS NOT INITIAL.
      DATA(lv_act_key) = |{ lv_obj_fld }={ lv_low_str }-{ lv_high_str }|.
      READ TABLE gt_invalid_items WITH KEY agr_name = lv_role_raw item = lv_act_key TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        APPEND VALUE ty_invalid_item(
          agr_name = lv_role_raw
          item     = lv_act_key
          reason   = lv_act_inv_rsn
        ) TO gt_invalid_items.
      ENDIF.
      CONTINUE.
    ENDIF.

    IF lv_object = 'S_START' AND ( lv_field = 'AUTHPGMID' OR lv_field = 'AUTHOBJTYP' ).
      IF lv_low_str <> ''' ''' AND lv_low_str <> ''''''.
        TRANSLATE lv_low_str TO UPPER CASE.
      ENDIF.
      IF lv_high_str <> ''' ''' AND lv_high_str <> ''''''.
        TRANSLATE lv_high_str TO UPPER CASE.
      ENDIF.
      IF ( lv_low_str <> ''' ''' AND strlen( lv_low_str ) > 4 )
         OR ( lv_high_str <> ''' ''' AND strlen( lv_high_str ) > 4 ).
        DATA(lv_sta_rng) = COND string(
          WHEN lv_high_str IS NOT INITIAL THEN |{ lv_low_str }-{ lv_high_str }|
          ELSE lv_low_str ).
        DATA(lv_sta_key) = |{ lv_obj_fld }={ lv_sta_rng }|.
        READ TABLE gt_invalid_items WITH KEY agr_name = lv_role_raw item = lv_sta_key TRANSPORTING NO FIELDS.
        IF sy-subrc <> 0.
          APPEND VALUE ty_invalid_item(
            agr_name = lv_role_raw
            item     = lv_sta_key
            reason   = |Value exceeds SAP 4-char limit for '{ lv_obj_fld }'. Skipped.|
          ) TO gt_invalid_items.
        ENDIF.
        CONTINUE.
      ENDIF.
    ENDIF.

    " Apply conversion exit ALPHA on condensed string (avoids CHAR 40 trailing-blank CO bug)
    IF lv_field = 'PS_VERNR'.
      IF lv_low_str IS NOT INITIAL AND strlen( lv_low_str ) <= 8 AND lv_low_str CO '0123456789'.
        lv_vnr_8 = lv_low_str.
        CALL FUNCTION 'CONVERSION_EXIT_ALPHA_INPUT'
          EXPORTING
            input  = lv_vnr_8
          IMPORTING
            output = lv_vnr_8.
        lv_low_str = lv_vnr_8.
      ENDIF.
      IF lv_high_str IS NOT INITIAL AND strlen( lv_high_str ) <= 8 AND lv_high_str CO '0123456789'.
        lv_vnr_8 = lv_high_str.
        CALL FUNCTION 'CONVERSION_EXIT_ALPHA_INPUT'
          EXPORTING
            input  = lv_vnr_8
          IMPORTING
            output = lv_vnr_8.
        lv_high_str = lv_vnr_8.
      ENDIF.
    ELSEIF lv_field = 'KOSTL' OR lv_field = 'PRCTR'.
      IF lv_low_str IS NOT INITIAL AND strlen( lv_low_str ) <= 10 AND lv_low_str CO '0123456789'.
        lv_alpha_obj_10 = lv_low_str.
        CALL FUNCTION 'CONVERSION_EXIT_ALPHA_INPUT'
          EXPORTING
            input  = lv_alpha_obj_10
          IMPORTING
            output = lv_alpha_obj_10.
        lv_low_str = lv_alpha_obj_10.
      ENDIF.
      IF lv_high_str IS NOT INITIAL AND strlen( lv_high_str ) <= 10 AND lv_high_str CO '0123456789'.
        lv_alpha_obj_10 = lv_high_str.
        CALL FUNCTION 'CONVERSION_EXIT_ALPHA_INPUT'
          EXPORTING
            input  = lv_alpha_obj_10
          IMPORTING
            output = lv_alpha_obj_10.
        lv_high_str = lv_alpha_obj_10.
      ENDIF.
    ENDIF.

    " Generic range-integrity validation AFTER uppercase & ALPHA padding so numeric ranges compare accurately
    IF lv_high_str IS NOT INITIAL.
      DATA(lv_lo_cmp) = COND string( WHEN lv_low_str  = ''' ''' THEN ` ` ELSE lv_low_str ).
      DATA(lv_hi_cmp) = COND string( WHEN lv_high_str = ''' ''' THEN ` ` ELSE lv_high_str ).
      CLEAR lv_act_inv_rsn.
      IF lv_low_str IS INITIAL OR lv_low_str CA '*+' OR lv_high_str CA '*+'
         OR lv_low_str CS ' - ' OR lv_high_str CS ' - '.
        lv_act_inv_rsn = |Invalid or wildcard range for '{ lv_obj_fld }'. Skipped.|.
      ELSEIF lv_lo_cmp > lv_hi_cmp.
        lv_act_inv_rsn = |Invalid range '{ lv_low_str }-{ lv_high_str }' (low > high) for '{ lv_obj_fld }'. Skipped.|.
      ENDIF.
      IF lv_act_inv_rsn IS NOT INITIAL.
        DATA(lv_rng_key) = |{ lv_obj_fld }={ lv_low_str }-{ lv_high_str }|.
        READ TABLE gt_invalid_items WITH KEY agr_name = lv_role_raw item = lv_rng_key TRANSPORTING NO FIELDS.
        IF sy-subrc <> 0.
          APPEND VALUE ty_invalid_item(
            agr_name = lv_role_raw
            item     = lv_rng_key
            reason   = lv_act_inv_rsn
          ) TO gt_invalid_items.
        ENDIF.
        CONTINUE.
      ENDIF.
    ENDIF.

    IF strlen( lv_low_str ) > 40 OR strlen( lv_high_str ) > 40.
      DATA(lv_len_rng) = COND string(
        WHEN lv_high_str IS NOT INITIAL THEN |{ lv_low_str }-{ lv_high_str }|
        ELSE lv_low_str ).
      DATA(lv_len_key) = |{ lv_obj_fld }={ lv_len_rng }|.
      READ TABLE gt_invalid_items WITH KEY agr_name = lv_role_raw item = lv_len_key TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        APPEND VALUE ty_invalid_item(
          agr_name = lv_role_raw
          item     = lv_len_key
          reason   = |Value exceeds SAP 40-char limit for '{ lv_obj_fld }'. Skipped.|
        ) TO gt_invalid_items.
      ENDIF.
      CONTINUE.
    ENDIF.

    " Optional explicit authorization instance (col 5, AGR_1251-AUTH, max 12 chars)
    lv_auth_str = to_upper( condense( ls_raw-col5 ) ).
    IF strlen( lv_auth_str ) > 12.
      DATA(lv_auth_key) = |{ lv_obj_fld }@{ lv_auth_str }|.
      READ TABLE gt_invalid_items WITH KEY agr_name = lv_role_raw item = lv_auth_key TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        APPEND VALUE ty_invalid_item(
          agr_name = lv_role_raw
          item     = lv_auth_key
          reason   = |Auth instance '{ lv_auth_str }' exceeds SAP 12-character limit for '{ lv_obj_fld }'. Skipped.|
        ) TO gt_invalid_items.
      ENDIF.
      CONTINUE.
    ENDIF.
    lv_auth_in = lv_auth_str.

    lv_low  = lv_low_str.
    lv_high = lv_high_str.

    " Deduplicate identical (agr_name, object, field, val_low, val_high, auth) CSV rows
    DATA(lv_dup_auth) = abap_false.
    LOOP AT gt_role_auths TRANSPORTING NO FIELDS
      WHERE agr_name = lv_role AND object = lv_object AND field = lv_field
        AND val_low = lv_low AND val_high = lv_high AND auth = lv_auth_in.
      lv_dup_auth = abap_true.
      EXIT.
    ENDLOOP.
    IF lv_dup_auth = abap_true.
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

    " Insert into sorted role authorization table
    INSERT VALUE ty_role_auth(
      agr_name = lv_role
      object   = lv_object
      field    = lv_field
      val_low  = lv_low
      val_high = lv_high
      auth     = lv_auth_in
    ) INTO TABLE gt_role_auths.
  ENDLOOP.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form process_object_update
*&---------------------------------------------------------------------*
FORM process_object_update.
  DATA: ls_res        TYPE ty_alv_result,
        lt_pt1250     TYPE ty_t_pt1250,
        lt_pt1251     TYPE ty_t_pt1251,
        lt_bapiret    TYPE STANDARD TABLE OF bapiret2,
        lv_agr_chk    TYPE agr_name,
        lv_parent_chk TYPE agr_name,
        lv_upd_cnt    TYPE i,
        lv_skip_cnt   TYPE i,
        lv_cons_cnt   TYPE i,
        lv_upd_det    TYPE string,
        lv_skip_det   TYPE string,
        lv_cons_det   TYPE string,
        lv_prot_det   TYPE string,
        lv_mod1250    TYPE abap_bool,
        lv_gen_subrc  TYPE sy-subrc,
        lv_gen_err    TYPE string,
        lv_save_err   TYPE string,
        lv_chk_color  TYPE char10,
        lv_chk_msg    TYPE c LENGTH 255,
        lv_inst_det   TYPE string,
        lv_cov_det    TYPE string.

  CLEAR gt_results.

  " Report any oversized (>30 char) CSV role names explicitly
  LOOP AT gt_oversized_roles INTO DATA(lv_bad_role).
    CLEAR ls_res.
    ls_res-status   = gc_status_err.
    ls_res-action   = 'ERROR'.
    ls_res-agr_name = lv_bad_role.
    ls_res-message  = |Role name exceeds SAP 30-character limit: '{ lv_bad_role }'.|.
    APPEND ls_res TO gt_results.
  ENDLOOP.

  LOOP AT gt_invalid_items INTO DATA(ls_bad_of).
    CLEAR ls_res.
    ls_res-status   = gc_status_err.
    ls_res-action   = 'ERROR'.
    ls_res-agr_name = ls_bad_of-agr_name.
    ls_res-message  = ls_bad_of-reason.
    APPEND ls_res TO gt_results.
  ENDLOOP.

  LOOP AT gt_roles INTO DATA(ls_role).
    CLEAR: ls_res, lt_pt1250, lt_pt1251, lt_bapiret,
           lv_agr_chk, lv_parent_chk, lv_upd_cnt, lv_skip_cnt,
           lv_cons_cnt, lv_upd_det, lv_skip_det, lv_cons_det,
           lv_prot_det, lv_mod1250, lv_gen_subrc, lv_gen_err,
           lv_save_err, lv_chk_color, lv_chk_msg,
           lv_inst_det, lv_cov_det.

    ls_res-agr_name      = ls_role-agr_name.
    ls_res-auth_file_cnt = ls_role-item_cnt.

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

    " Fetch Role Description from AGR_TEXTS
    SELECT SINGLE text FROM agr_texts INTO @ls_res-role_desc
      WHERE agr_name = @ls_role-agr_name AND spras = @sy-langu AND line = '00000'.
    IF sy-subrc <> 0.
      SELECT SINGLE text FROM agr_texts INTO @ls_res-role_desc
        WHERE agr_name = @ls_role-agr_name AND line = '00000'.
    ENDIF.

    " TOCTOU Prevention (HIGH-1): Enqueue role BEFORE reading AGR_1250/1251 in Real Execution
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
    " 2. Read Existing Authorization Data ONCE via Standard PFCG FMs
    "    Strictly check sy-subrc to prevent saving an empty table!
    " -----------------------------------------------------------------
    CALL FUNCTION 'PRGN_1250_READ_AUTH_DATA'
      EXPORTING
        activity_group    = ls_role-agr_name
        no_texts          = 'X'
      TABLES
        auth_data         = lt_pt1250
      EXCEPTIONS
        no_data_available = 1
        OTHERS            = 2.

    IF sy-subrc = 1 OR lt_pt1250 IS INITIAL.
      IF lv_enq_held = abap_true.
        CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
          EXPORTING
            activity_group = ls_role-agr_name
          EXCEPTIONS
            OTHERS         = 0.
      ENDIF.
      ls_res-status  = gc_status_warn.
      ls_res-action  = 'NO-AUTH'.
      ls_res-message = |Role '{ ls_role-agr_name }' contains no authorization data (AGR_1250 empty).|.
      APPEND ls_res TO gt_results.
      CONTINUE.
    ELSEIF sy-subrc = 2.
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
      ls_res-message = |Role '{ ls_role-agr_name }' contains no authorization data (AGR_1251 empty).|.
      APPEND ls_res TO gt_results.
      CONTINUE.
    ELSEIF sy-subrc = 2.
      IF lv_enq_held = abap_true.
        CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
          EXPORTING
            activity_group = ls_role-agr_name
          EXCEPTIONS
            OTHERS         = 0.
      ENDIF.
      ls_res-status  = gc_status_err.
      ls_res-action  = 'ERROR'.
      ls_res-message = |Failed to read AGR_1251 field values for role '{ ls_role-agr_name }'.|.
      APPEND ls_res TO gt_results.
      CONTINUE.
    ENDIF.

    " Assemble distinct (object, field) pairs from input file for this role
    DATA: lt_distinct_of TYPE ty_t_obj_fld.
    CLEAR lt_distinct_of.

    LOOP AT gt_role_auths INTO DATA(ls_raw_auth) WHERE agr_name = ls_role-agr_name.
      READ TABLE lt_distinct_of WITH KEY object = ls_raw_auth-object field = ls_raw_auth-field
                                         auth = ls_raw_auth-auth TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        APPEND VALUE ty_obj_fld( object = ls_raw_auth-object field = ls_raw_auth-field
                                 auth = ls_raw_auth-auth ) TO lt_distinct_of.
      ENDIF.
    ENDLOOP.

    " -----------------------------------------------------------------
    " 3. Validate & Apply Changes:
    "    - Loop 1: Explicit Col 5 (AGR_1251-AUTH) -> surgical single-instance update
    "    - Loop 2: Blank Col 5 -> combine role + CSV safely, protect SU24, consolidate lossless
    " -----------------------------------------------------------------
    DATA(lv_sval_abort) = abap_false.
    DATA(lv_sval_msg)   = ``.

    " Pre-validate explicit Col 5 target instances before any change
    LOOP AT lt_distinct_of INTO DATA(ls_exp_chk) WHERE auth IS NOT INITIAL.
      IF line_exists( gt_usorg_map[ field = ls_exp_chk-field ] ).
        CONTINUE.
      ENDIF.
      DATA(lv_fld_has_act) = abap_false.
      LOOP AT lt_pt1251 INTO DATA(ls_ep_chk)
        WHERE object = ls_exp_chk-object AND field = ls_exp_chk-field
          AND deleted = space AND copied <> 'I'.
        LOOP AT lt_pt1250 TRANSPORTING NO FIELDS
          WHERE object = ls_ep_chk-object AND auth = ls_ep_chk-auth
            AND deleted = space AND copied <> 'I'.
          lv_fld_has_act = abap_true.
          EXIT.
        ENDLOOP.
        IF lv_fld_has_act = abap_true.
          EXIT.
        ENDIF.
      ENDLOOP.
      IF lv_fld_has_act = abap_false.
        CONTINUE.
      ENDIF.
      DATA(lv_exp_ok) = abap_false.
      LOOP AT lt_pt1250 TRANSPORTING NO FIELDS
        WHERE object = ls_exp_chk-object AND auth = ls_exp_chk-auth
          AND deleted = space AND copied <> 'I'.
        lv_exp_ok = abap_true.
        EXIT.
      ENDLOOP.
      IF lv_exp_ok = abap_false.
        lv_sval_abort = abap_true.
        lv_sval_msg   = |Auth instance '{ ls_exp_chk-auth }' of object { ls_exp_chk-object } |
          && |does not exist or is inactive in role '{ ls_role-agr_name }'. No changes made.|.
        EXIT.
      ENDIF.
    ENDLOOP.

    " Loop 1: Explicit Col 5 rows (single-instance surgical update)
    IF lv_sval_abort = abap_false.
      LOOP AT lt_distinct_of INTO DATA(ls_of) WHERE auth IS NOT INITIAL.
        IF line_exists( gt_usorg_map[ field = ls_of-field ] ).
          lv_skip_cnt = lv_skip_cnt + 1.
          IF lv_skip_det IS INITIAL.
            lv_skip_det = |{ ls_of-object }-{ ls_of-field }(OrgLvl)|.
          ELSEIF strlen( lv_skip_det ) < 150.
            lv_skip_det = |{ lv_skip_det }, { ls_of-object }-{ ls_of-field }(OrgLvl)|.
          ENDIF.
          CONTINUE.
        ENDIF.

        DATA(lv_has_exp_fld) = abap_false.
        LOOP AT lt_pt1251 INTO DATA(ls_p_chk)
          WHERE object = ls_of-object AND auth = ls_of-auth AND field = ls_of-field
            AND deleted = space AND copied <> 'I'.
          LOOP AT lt_pt1250 TRANSPORTING NO FIELDS
            WHERE object = ls_p_chk-object AND auth = ls_p_chk-auth
              AND deleted = space AND copied <> 'I'.
            lv_has_exp_fld = abap_true.
            EXIT.
          ENDLOOP.
          IF lv_has_exp_fld = abap_true.
            EXIT.
          ENDIF.
        ENDLOOP.

        IF lv_has_exp_fld = abap_false.
          DATA(lv_oth_act) = abap_false.
          LOOP AT lt_pt1251 INTO DATA(ls_o_chk)
            WHERE object = ls_of-object AND field = ls_of-field
              AND deleted = space AND copied <> 'I'.
            LOOP AT lt_pt1250 TRANSPORTING NO FIELDS
              WHERE object = ls_o_chk-object AND auth = ls_o_chk-auth
                AND deleted = space AND copied <> 'I'.
              lv_oth_act = abap_true.
              EXIT.
            ENDLOOP.
            IF lv_oth_act = abap_true.
              EXIT.
            ENDIF.
          ENDLOOP.
          " Decision 1(A): blank-cell reset '*' for an object/field not present in this role -> skip silently
          DATA(lv_exp_only_star) = abap_true.
          DATA(lv_exp_has_row)   = abap_false.
          LOOP AT gt_role_auths INTO DATA(ls_est_chk)
            WHERE agr_name = ls_role-agr_name AND object = ls_of-object
              AND field = ls_of-field AND auth = ls_of-auth.
            lv_exp_has_row = abap_true.
            IF ls_est_chk-val_low <> '*' OR ls_est_chk-val_high IS NOT INITIAL.
              lv_exp_only_star = abap_false.
              EXIT.
            ENDIF.
          ENDLOOP.
          IF lv_oth_act = abap_false AND lv_exp_has_row = abap_true AND lv_exp_only_star = abap_true.
            CONTINUE.
          ENDIF.
          lv_skip_cnt = lv_skip_cnt + 1.
          DATA(lv_exp_skp) = COND string(
            WHEN lv_oth_act = abap_true
            THEN |{ ls_of-object }-{ ls_of-field }(not in { ls_of-auth })|
            ELSE |{ ls_of-object }-{ ls_of-field }| ).
          IF lv_skip_det IS INITIAL.
            lv_skip_det = lv_exp_skp.
          ELSEIF strlen( lv_skip_det ) < 150.
            lv_skip_det = |{ lv_skip_det }, { lv_exp_skp }|.
          ENDIF.
          CONTINUE.
        ENDIF.

        DATA lt_obj_csv_vals TYPE ty_t_role_auth.
        PERFORM expand_csv_field_vals USING    ls_role-agr_name ls_of-object ls_of-field ls_of-auth
                                      CHANGING lt_obj_csv_vals lv_skip_cnt lv_skip_det.
        IF lt_obj_csv_vals IS INITIAL.
          CONTINUE.
        ENDIF.

        DATA(lv_any_inst_chg) = abap_false.
        DATA: lv_disp_val TYPE string.
        CLEAR lv_disp_val.

        DATA: lt_cur_inst    TYPE STANDARD TABLE OF pt1251,
              lt_target_vals TYPE STANDARD TABLE OF ty_role_auth.
        CLEAR: lt_cur_inst, lt_target_vals.

        LOOP AT lt_pt1251 INTO DATA(ls_ci)
          WHERE object = ls_of-object AND auth = ls_of-auth AND field = ls_of-field
            AND deleted = space AND copied <> 'I'.
          APPEND ls_ci TO lt_cur_inst.
        ENDLOOP.

        IF rb_app = abap_true.
          LOOP AT lt_cur_inst INTO DATA(ls_keep_p)
            WHERE low IS NOT INITIAL OR high IS NOT INITIAL.
            READ TABLE lt_target_vals WITH KEY val_low = ls_keep_p-low val_high = ls_keep_p-high
              TRANSPORTING NO FIELDS.
            IF sy-subrc <> 0.
              APPEND VALUE ty_role_auth(
                agr_name = ls_role-agr_name
                object   = ls_of-object
                field    = ls_of-field
                val_low  = ls_keep_p-low
                val_high = ls_keep_p-high
              ) TO lt_target_vals.
            ENDIF.
          ENDLOOP.
        ENDIF.

        LOOP AT lt_obj_csv_vals INTO DATA(ls_new).
          READ TABLE lt_target_vals WITH KEY val_low = ls_new-val_low val_high = ls_new-val_high
            TRANSPORTING NO FIELDS.
          IF sy-subrc <> 0.
            APPEND ls_new TO lt_target_vals.
          ENDIF.
        ENDLOOP.

        DATA(lv_inst_chg) = abap_false.
        IF lines( lt_cur_inst ) <> lines( lt_target_vals ).
          lv_inst_chg = abap_true.
        ELSE.
          LOOP AT lt_target_vals INTO DATA(ls_tv).
            READ TABLE lt_cur_inst WITH KEY low = ls_tv-val_low high = ls_tv-val_high
              TRANSPORTING NO FIELDS.
            IF sy-subrc <> 0.
              lv_inst_chg = abap_true.
              EXIT.
            ENDIF.
          ENDLOOP.
        ENDIF.

        IF lv_inst_chg = abap_true.
          IF ls_of-object = 'S_START'.
            PERFORM check_s_start_auth USING ls_of-field ls_of-auth lt_pt1251 lt_target_vals
                                       CHANGING lv_sval_abort lv_sval_msg.
          ELSE.
            LOOP AT lt_target_vals INTO DATA(ls_sv_chk).
              READ TABLE lt_cur_inst WITH KEY low = ls_sv_chk-val_low high = ls_sv_chk-val_high
                TRANSPORTING NO FIELDS.
              IF sy-subrc = 0.
                CONTINUE.
              ENDIF.
              PERFORM check_obj_val_auth USING ls_of-object ls_of-field
                                               ls_sv_chk-val_low ls_sv_chk-val_high
                                         CHANGING lv_sval_abort lv_sval_msg.
              IF lv_sval_abort = abap_true.
                EXIT.
              ENDIF.
            ENDLOOP.
            IF lv_sval_abort = abap_false.
              LOOP AT lt_cur_inst INTO DATA(ls_sv_old)
                WHERE ( low IS NOT INITIAL OR high IS NOT INITIAL )
                  AND low <> '-1' AND low <> '$'.
                READ TABLE lt_target_vals WITH KEY val_low = ls_sv_old-low val_high = ls_sv_old-high
                  TRANSPORTING NO FIELDS.
                IF sy-subrc <> 0.
                  PERFORM check_obj_val_auth USING ls_of-object ls_of-field
                                                   ls_sv_old-low ls_sv_old-high
                                             CHANGING lv_sval_abort lv_sval_msg.
                  IF lv_sval_abort = abap_true.
                    EXIT.
                  ENDIF.
                ENDIF.
              ENDLOOP.
            ENDIF.
          ENDIF.
          IF lv_sval_abort = abap_true.
            EXIT.
          ENDIF.

          lv_any_inst_chg = abap_true.

          DATA: lv_old_txt TYPE string,
                lv_new_txt TYPE string.
          CLEAR: lv_old_txt, lv_new_txt.
          LOOP AT lt_cur_inst INTO DATA(ls_old_d).
            DATA(lv_old_one) = COND string( WHEN ls_old_d-high IS NOT INITIAL
                                            THEN |{ ls_old_d-low }-{ ls_old_d-high }|
                                            ELSE |{ ls_old_d-low }| ).
            lv_old_txt = COND #( WHEN lv_old_txt IS INITIAL THEN lv_old_one
                                 ELSE |{ lv_old_txt },{ lv_old_one }| ).
          ENDLOOP.
          LOOP AT lt_target_vals INTO DATA(ls_new_d).
            DATA(lv_new_one) = COND string( WHEN ls_new_d-val_high IS NOT INITIAL
                                            THEN |{ ls_new_d-val_low }-{ ls_new_d-val_high }|
                                            ELSE |{ ls_new_d-val_low }| ).
            lv_new_txt = COND #( WHEN lv_new_txt IS INITIAL THEN lv_new_one
                                 ELSE |{ lv_new_txt },{ lv_new_one }| ).
          ENDLOOP.
          IF lv_old_txt IS INITIAL.
            lv_old_txt = '(open)'.
          ENDIF.
          IF strlen( lv_inst_det ) < 400.
            DATA(lv_det_one) = |{ ls_of-object }/{ ls_of-auth } { ls_of-field }: { lv_old_txt } -> { lv_new_txt }|.
            lv_inst_det = COND #(
              WHEN lv_inst_det IS INITIAL THEN lv_det_one
              ELSE |{ lv_inst_det }; { lv_det_one }| ).
          ENDIF.

          READ TABLE lt_target_vals INTO DATA(ls_first_nv) INDEX 1.
          IF sy-subrc = 0 AND lv_disp_val IS INITIAL.
            lv_disp_val = COND #( WHEN ls_first_nv-val_high IS NOT INITIAL
                                  THEN |{ ls_first_nv-val_low }-{ ls_first_nv-val_high }|
                                  ELSE |{ ls_first_nv-val_low }| ).
          ENDIF.

          READ TABLE lt_cur_inst INTO DATA(ls_tmpl) INDEX 1.
          IF sy-subrc = 0.
            DATA(lv_has_u_fld)    = abap_false.
            DATA(lv_overrode_std) = abap_false.
            LOOP AT lt_cur_inst INTO DATA(ls_chk_mod).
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
              WHERE object = ls_of-object AND auth = ls_of-auth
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

            DELETE lt_pt1251 WHERE object = ls_of-object AND auth = ls_of-auth
                               AND field = ls_of-field
                               AND deleted = space AND copied <> 'I'.

            LOOP AT lt_target_vals INTO DATA(ls_fv).
              DATA(ls_new_51) = ls_tmpl.
              ls_new_51-low      = ls_fv-val_low.
              ls_new_51-high     = ls_fv-val_high.
              ls_new_51-modified = lv_fld_mod.
              READ TABLE lt_cur_inst INTO DATA(ls_orig_v)
                WITH KEY low = ls_fv-val_low high = ls_fv-val_high.
              IF sy-subrc = 0 AND ls_orig_v-neu IS NOT INITIAL.
                ls_new_51-neu = ls_orig_v-neu.
              ELSE.
                ls_new_51-neu = COND #( WHEN ls_tmpl-neu IS NOT INITIAL THEN ls_tmpl-neu ELSE 'O' ).
              ENDIF.
              APPEND ls_new_51 TO lt_pt1251.
            ENDLOOP.
          ENDIF.
        ENDIF.

        IF lv_any_inst_chg = abap_true.
          lv_upd_cnt = lv_upd_cnt + 1.
          IF lv_upd_det IS INITIAL.
            lv_upd_det = |{ ls_of-object }-{ ls_of-field }={ lv_disp_val }|.
          ELSEIF strlen( lv_upd_det ) < 150.
            lv_upd_det = |{ lv_upd_det }, { ls_of-object }-{ ls_of-field }={ lv_disp_val }|.
          ENDIF.
        ENDIF.
      ENDLOOP.
    ENDIF.

    " Loop 2: Blank Col 5 objects (combine + SU24 protection + lossless consolidation)
    IF lv_sval_abort = abap_false.
      DATA lt_auto_objs TYPE STANDARD TABLE OF xuobject WITH DEFAULT KEY.
      CLEAR lt_auto_objs.
      LOOP AT lt_distinct_of INTO DATA(ls_ao) WHERE auth IS INITIAL.
        READ TABLE lt_auto_objs WITH KEY table_line = ls_ao-object TRANSPORTING NO FIELDS.
        IF sy-subrc <> 0.
          APPEND ls_ao-object TO lt_auto_objs.
        ENDIF.
      ENDLOOP.
      LOOP AT lt_auto_objs INTO DATA(lv_auto_obj).
        PERFORM process_object_auto_group USING    ls_role-agr_name lv_auto_obj lt_distinct_of
                                          CHANGING lt_pt1250 lt_pt1251 lv_mod1250
                                                   lv_upd_cnt lv_upd_det
                                                   lv_skip_cnt lv_skip_det
                                                   lv_cons_cnt lv_cons_det
                                                   lv_prot_det lv_inst_det lv_cov_det
                                                   lv_sval_abort lv_sval_msg.
        IF lv_sval_abort = abap_true.
          EXIT.
        ENDIF.
      ENDLOOP.
    ENDIF.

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

    ls_res-auth_upd_cnt  = lv_upd_cnt.
    ls_res-auth_skip_cnt = lv_skip_cnt.
    ls_res-auth_upd_det  = lv_upd_det.
    ls_res-auth_skip_det = lv_skip_det.

    " -----------------------------------------------------------------
    " 4. Simulation Mode
    " -----------------------------------------------------------------
    IF p_test = abap_true.
      SELECT SINGLE profile FROM agr_1016 INTO @ls_res-profile
        WHERE agr_name = @ls_role-agr_name.

      IF lv_upd_cnt > 0 OR lv_cons_cnt > 0.
        ls_res-status  = gc_status_ok.
        ls_res-action  = 'SIMULATE'.
        IF lv_upd_cnt > 0 AND lv_cons_cnt > 0.
          ls_res-message = |[Simulated] { lv_upd_cnt } auth field(s) will be updated and |
            && |{ lv_cons_cnt } redundant instance(s) consolidated.|.
        ELSEIF lv_upd_cnt > 0.
          ls_res-message = |[Simulated] { lv_upd_cnt } auth field(s) will be updated.|.
        ELSE.
          ls_res-message = |[Simulated] { lv_cons_cnt } redundant instance(s) will be consolidated.|.
        ENDIF.
      ELSE.
        ls_res-status  = COND #( WHEN lv_skip_cnt > 0 THEN gc_status_warn ELSE gc_status_ok ).
        ls_res-action  = 'UP-TO-DATE'.
        ls_res-message = |[Simulated] All matching auth fields are already up-to-date.|.
        IF p_genprf = abap_true.
          DATA(lv_sim_skip_m) = abap_false.
          IF lv_is_master_role = abap_true.
            SELECT SINGLE @abap_true FROM agr_1252
              WHERE agr_name = @ls_role-agr_name AND low = @space AND high = @space
              INTO @lv_sim_skip_m.
          ENDIF.
          IF lv_sim_skip_m = abap_false.
            DATA: lv_sim_col TYPE char10,
                  lv_sim_msg TYPE char200,
                  lv_sim_noa TYPE char01.
            CLEAR: lv_sim_col, lv_sim_msg, lv_sim_noa.
            CALL FUNCTION 'PRGN_CHECK_PROFILE_STATUS'
              EXPORTING
                activity_group        = ls_role-agr_name
              IMPORTING
                message_text          = lv_sim_msg
                led_color             = lv_sim_col
                no_authorization_data = lv_sim_noa
              EXCEPTIONS
                OTHERS                = 1.
            IF lv_sim_noa = 'X'.
              ls_res-status  = gc_status_warn.
              ls_res-action  = 'NO-AUTH'.
              ls_res-message = |[Simulated] Auth fields match, but role has no active authorization data (profile skipped).|.
            ELSEIF lv_sim_col <> 'GREEN'.
              ls_res-action  = 'SIMULATE'.
              ls_res-message = |[Simulated] Auth fields match; profile status is { lv_sim_col } - would { COND string( WHEN p_star = abap_true THEN 'fill open auths with ''*'' and ' ELSE '' ) }regenerate profile.|.
            ENDIF.
          ENDIF.
        ENDIF.
      ENDIF.

      IF lv_skip_cnt > 0.
        IF ls_res-status = gc_status_ok.
          ls_res-status = gc_status_warn.
        ENDIF.
        ls_res-message = |{ ls_res-message } { lv_skip_cnt } item(s) in CSV skipped (not in role / OrgLvl / TACTZ).|.
      ENDIF.
      IF lv_parent_chk IS NOT INITIAL AND ( lv_upd_cnt > 0 OR lv_cons_cnt > 0 ).
        ls_res-message = |{ ls_res-message } [Note: Derived of { lv_parent_chk } - PFCG Adjust from Master will overwrite non-org changes].|.
      ENDIF.

      PERFORM append_instance_notes USING    lv_inst_det lv_cons_det lv_prot_det lv_cov_det
                                    CHANGING ls_res-message.
      APPEND ls_res TO gt_results.
      CONTINUE.
    ENDIF.

    " -----------------------------------------------------------------
    " 5. Real Run Execution (Enqueue held from Step 2 -> Pre-check Gen -> Save -> Timestamp -> Commit -> Dequeue -> Gen)
    " -----------------------------------------------------------------
    IF lv_upd_cnt > 0 OR lv_cons_cnt > 0.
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

      " Clear PRGN_AUTH cache after COMMIT/ROLLBACK drops _scope = '2' lock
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

      DATA(lv_run_chg_txt) = COND string(
        WHEN lv_upd_cnt > 0 AND lv_cons_cnt > 0
          THEN |Updated { lv_upd_cnt } auth field(s) & consolidated { lv_cons_cnt } instance(s)|
        WHEN lv_upd_cnt > 0
          THEN |Updated { lv_upd_cnt } auth field(s)|
        ELSE |Consolidated { lv_cons_cnt } redundant instance(s)| ).

      " Regenerate Authorization Profile (only check LED when lv_eff_genprf = 'X')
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
          ls_res-message = |{ lv_run_chg_txt }. Profile Red: { lv_gen_err } { lv_chk_msg }|.
        ELSEIF lv_gen_subrc <> 0 OR lv_gen_err IS NOT INITIAL.
          ls_res-status  = gc_status_warn.
          ls_res-action  = 'WARNING'.
          ls_res-message = |{ lv_run_chg_txt }. Profile warning: { lv_gen_err } { lv_chk_msg }|.
        ELSEIF lv_chk_color = 'GREEN'.
          ls_res-status  = gc_status_ok.
          ls_res-action  = 'UPDATED'.
          ls_res-message = |{ lv_run_chg_txt }. Profile '{ ls_res-profile }' is GREEN.|.
        ELSEIF lv_chk_color = 'YELLOW'.
          ls_res-status  = gc_status_warn.
          ls_res-action  = 'UPDATED'.
          ls_res-message = |{ lv_run_chg_txt }. Profile Yellow: { lv_chk_msg }|.
        ELSE.
          ls_res-status  = gc_status_warn.
          ls_res-action  = 'UPDATED'.
          ls_res-message = |{ lv_run_chg_txt }. Profile status: { lv_chk_color } { lv_chk_msg }|.
        ENDIF.
      ELSE.
        SELECT SINGLE profile FROM agr_1016 INTO @ls_res-profile
          WHERE agr_name = @ls_role-agr_name.
        ls_res-status  = gc_status_ok.
        ls_res-action  = 'UPDATED'.
        IF lv_skip_m_gen = abap_true AND p_genprf = abap_true.
          ls_res-message = |{ lv_run_chg_txt } on Master Role (blank orgs: profile generation skipped).|.
        ELSE.
          ls_res-message = |{ lv_run_chg_txt }. Profile regeneration skipped.|.
        ENDIF.
      ENDIF.

      IF lv_skip_cnt > 0.
        IF ls_res-status = gc_status_ok.
          ls_res-status = gc_status_warn.
        ENDIF.
        ls_res-message = |{ ls_res-message } { lv_skip_cnt } item(s) in CSV skipped (not in role / OrgLvl / TACTZ).|.
      ENDIF.
      IF lv_parent_chk IS NOT INITIAL.
        ls_res-message = |{ ls_res-message } [Note: Derived of { lv_parent_chk } - PFCG Adjust from Master will overwrite non-org changes].|.
      ENDIF.

    ELSE.
      IF lv_enq_held = abap_true.
        CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
          EXPORTING
            activity_group = ls_role-agr_name
          EXCEPTIONS
            OTHERS         = 0.
      ENDIF.
      SELECT SINGLE profile FROM agr_1016 INTO @ls_res-profile
        WHERE agr_name = @ls_role-agr_name.

      ls_res-status  = COND #( WHEN lv_skip_cnt > 0 THEN gc_status_warn ELSE gc_status_ok ).
      ls_res-action  = 'UP-TO-DATE'.
      ls_res-message = |All matching auth fields in role are already up-to-date.|.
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
            ls_res-message = 'Auth fields matched, but role has no active authorization data in SAP (profile skipped).'.
          ELSEIF lv_chk_color <> 'GREEN'.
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
                ls_res-message = |Auth fields matched. Profile Red: { lv_gen_err } { lv_chk_msg }|.
              ELSEIF lv_gen_subrc <> 0 OR lv_gen_err IS NOT INITIAL.
                ls_res-status  = gc_status_warn.
                ls_res-action  = 'WARNING'.
                ls_res-message = |Auth fields matched. Profile warning: { lv_gen_err } { lv_chk_msg }|.
              ELSEIF lv_chk_color = 'GREEN'.
                ls_res-status  = COND #( WHEN lv_skip_cnt > 0 THEN gc_status_warn ELSE gc_status_ok ).
                ls_res-message = |Auth fields matched; regenerated Profile '{ ls_res-profile }' is GREEN.|.
              ELSE.
                ls_res-status  = gc_status_warn.
                ls_res-message = |Auth fields matched. Profile status: { lv_chk_color } { lv_chk_msg }|.
              ENDIF.
            ENDIF.
          ENDIF.
        ENDIF.
      ENDIF.
      IF lv_skip_cnt > 0.
        ls_res-message = |{ ls_res-message } { lv_skip_cnt } item(s) in CSV skipped (not in role / OrgLvl / TACTZ).|.
      ENDIF.
    ENDIF.

    PERFORM append_instance_notes USING    lv_inst_det lv_cons_det lv_prot_det lv_cov_det
                                  CHANGING ls_res-message.
    APPEND ls_res TO gt_results.
  ENDLOOP.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form append_instance_notes
*&---------------------------------------------------------------------*
FORM append_instance_notes USING    iv_inst_det TYPE string
                                    iv_cons_det TYPE string
                                    iv_prot_det TYPE string
                                    iv_cov_det  TYPE string
                           CHANGING cv_message  TYPE string.
  IF iv_inst_det IS NOT INITIAL.
    cv_message = |{ cv_message } Instances: { iv_inst_det }.|.
  ENDIF.
  IF iv_cons_det IS NOT INITIAL.
    cv_message = |{ cv_message } Consolidated: { iv_cons_det }.|.
  ENDIF.
  IF iv_prot_det IS NOT INITIAL.
    cv_message = |{ cv_message } SU24 kept: { iv_prot_det }.|.
  ENDIF.
  IF iv_cov_det IS NOT INITIAL.
    cv_message = |{ cv_message } Already covered: { iv_cov_det }.|.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form expand_csv_field_vals
*&---------------------------------------------------------------------*
* Validates/expands CSV values for one (object, field, auth) tuple
* against SAP TACTZ (for ACTVT) and deduplicates identical entries.
*&---------------------------------------------------------------------*
FORM expand_csv_field_vals USING    iv_role     TYPE agr_name
                                    iv_object   TYPE xuobject
                                    iv_field    TYPE xufield
                                    iv_auth     TYPE xuauth
                           CHANGING et_vals     TYPE ty_t_role_auth
                                    cv_skip_cnt TYPE i
                                    cv_skip_det TYPE string.
  CLEAR et_vals.

  IF iv_field = 'ACTVT' AND line_exists( gt_tactz[ brobj = iv_object ] ).
    LOOP AT gt_role_auths INTO DATA(ls_tz_in)
      WHERE agr_name = iv_role AND object = iv_object AND field = 'ACTVT'
        AND auth = iv_auth.
      DATA(lv_tz_row_cnt) = 0.
      IF ls_tz_in-val_low = '*' AND ls_tz_in-val_high IS INITIAL.
        READ TABLE et_vals WITH KEY val_low = '*' val_high = space TRANSPORTING NO FIELDS.
        IF sy-subrc <> 0.
          APPEND ls_tz_in TO et_vals.
        ENDIF.
        lv_tz_row_cnt = 1.
      ELSEIF ls_tz_in-val_high IS NOT INITIAL.
        DATA(lv_tz_lo) = CONV activ_auth( ls_tz_in-val_low ).
        DATA(lv_tz_hi) = CONV activ_auth( ls_tz_in-val_high ).
        LOOP AT gt_tactz INTO DATA(ls_tz_r)
          WHERE brobj = iv_object
            AND actvt >= lv_tz_lo
            AND actvt <= lv_tz_hi.
          lv_tz_row_cnt = lv_tz_row_cnt + 1.
          READ TABLE et_vals WITH KEY val_low = ls_tz_r-actvt val_high = space TRANSPORTING NO FIELDS.
          IF sy-subrc <> 0.
            APPEND VALUE ty_role_auth(
              agr_name = ls_tz_in-agr_name
              object   = ls_tz_in-object
              field    = ls_tz_in-field
              val_low  = ls_tz_r-actvt
              val_high = space
              auth     = ls_tz_in-auth
            ) TO et_vals.
          ENDIF.
        ENDLOOP.
      ELSEIF ls_tz_in-val_low CA '*+'.
        DATA(lv_tz_pat) = condense( CONV string( ls_tz_in-val_low ) ).
        IF lv_tz_pat CO 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789*+'.
          LOOP AT gt_tactz INTO ls_tz_r WHERE brobj = iv_object.
            DATA(lv_tz_act_s) = condense( CONV string( ls_tz_r-actvt ) ).
            IF lv_tz_act_s CP lv_tz_pat.
              lv_tz_row_cnt = lv_tz_row_cnt + 1.
              READ TABLE et_vals WITH KEY val_low = ls_tz_r-actvt val_high = space TRANSPORTING NO FIELDS.
              IF sy-subrc <> 0.
                APPEND VALUE ty_role_auth(
                  agr_name = ls_tz_in-agr_name
                  object   = ls_tz_in-object
                  field    = ls_tz_in-field
                  val_low  = ls_tz_r-actvt
                  val_high = space
                  auth     = ls_tz_in-auth
                ) TO et_vals.
              ENDIF.
            ENDIF.
          ENDLOOP.
        ENDIF.
      ELSE.
        DATA(lv_tz_str) = condense( CONV string( ls_tz_in-val_low ) ).
        IF strlen( lv_tz_str ) <= 2
           AND line_exists( gt_tactz[ brobj = iv_object actvt = ls_tz_in-val_low ] ).
          lv_tz_row_cnt = 1.
          READ TABLE et_vals WITH KEY val_low = ls_tz_in-val_low val_high = space TRANSPORTING NO FIELDS.
          IF sy-subrc <> 0.
            APPEND ls_tz_in TO et_vals.
          ENDIF.
        ENDIF.
      ENDIF.
      IF lv_tz_row_cnt = 0.
        cv_skip_cnt = cv_skip_cnt + 1.
        IF cv_skip_det IS INITIAL.
          cv_skip_det = |{ iv_object }-ACTVT={ ls_tz_in-val_low }(TACTZ)|.
        ELSEIF strlen( cv_skip_det ) < 150.
          cv_skip_det = |{ cv_skip_det }, { iv_object }-ACTVT={ ls_tz_in-val_low }(TACTZ)|.
        ENDIF.
      ENDIF.
    ENDLOOP.
  ELSE.
    LOOP AT gt_role_auths INTO DATA(ls_n_in)
      WHERE agr_name = iv_role AND object = iv_object AND field = iv_field
        AND auth = iv_auth.
      READ TABLE et_vals WITH KEY val_low = ls_n_in-val_low val_high = ls_n_in-val_high
        TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        APPEND ls_n_in TO et_vals.
      ENDIF.
    ENDLOOP.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form val_covers
*&---------------------------------------------------------------------*
* Does an existing instance value (iv_ilow/iv_ihigh) grant the CSV value
* (iv_clow/iv_chigh)? Exact match, '$VARBL' exact equality, full '*',
* range containment, or safe pattern match (e.g. 'Z*' covers 'ZFI01').
*&---------------------------------------------------------------------*
FORM val_covers USING    iv_ilow  TYPE xuval
                         iv_ihigh TYPE xuval
                         iv_clow  TYPE xuval
                         iv_chigh TYPE xuval
                CHANGING ev_cov   TYPE abap_bool.
  ev_cov = abap_false.
  IF iv_ilow CP '$*' OR iv_clow CP '$*'.
    ev_cov = xsdbool( iv_ilow = iv_clow AND iv_ihigh = iv_chigh ).
    RETURN.
  ENDIF.
  " Handle quoted-blank literal ''' ''' / '''''' explicitly (represents space, not 3-char string)
  IF iv_clow = ''' ''' OR iv_clow = ''''''.
    IF iv_chigh IS INITIAL.
      IF ( ( iv_ilow = ''' ''' OR iv_ilow = '''''' ) AND iv_ihigh IS INITIAL )
         OR ( iv_ilow = '*' AND iv_ihigh IS INITIAL )
         OR ( iv_ihigh IS NOT INITIAL
              AND ( iv_ilow = ''' ''' OR iv_ilow = '''''' OR iv_ilow IS INITIAL ) ).
        ev_cov = abap_true.
      ENDIF.
    ELSEIF iv_ilow = '*' AND iv_ihigh IS INITIAL.
      ev_cov = abap_true.
    ELSEIF iv_ihigh IS NOT INITIAL
           AND ( iv_ilow = ''' ''' OR iv_ilow = '''''' OR iv_ilow IS INITIAL )
           AND NOT ( iv_chigh CA '*+' )
           AND iv_chigh <= iv_ihigh.
      ev_cov = abap_true.
    ENDIF.
    RETURN.
  ENDIF.
  IF iv_ilow = ''' ''' OR iv_ilow = ''''''.
    IF iv_ihigh IS NOT INITIAL AND NOT ( iv_clow CA '*+' OR iv_chigh CA '*+' ).
      IF iv_chigh IS INITIAL OR iv_clow <= iv_chigh.
        DATA(lv_c_hi_b) = COND xuval( WHEN iv_chigh IS INITIAL THEN iv_clow ELSE iv_chigh ).
        IF lv_c_hi_b <= iv_ihigh.
          ev_cov = abap_true.
        ENDIF.
      ENDIF.
    ENDIF.
    RETURN.
  ENDIF.
  IF iv_ilow = iv_clow AND iv_ihigh = iv_chigh.
    ev_cov = abap_true.
  ELSEIF iv_ilow = '*' AND iv_ihigh IS INITIAL.
    ev_cov = abap_true.
  ELSEIF iv_ihigh IS NOT INITIAL.
    IF iv_clow CA '*+' OR iv_chigh CA '*+'.
      RETURN.
    ENDIF.
    IF iv_chigh IS NOT INITIAL AND iv_clow > iv_chigh.
      RETURN.
    ENDIF.
    DATA(lv_c_hi) = COND xuval( WHEN iv_chigh IS INITIAL THEN iv_clow ELSE iv_chigh ).
    IF iv_clow >= iv_ilow AND lv_c_hi <= iv_ihigh.
      ev_cov = abap_true.
    ENDIF.
  ELSEIF iv_ilow CA '*+' AND iv_chigh IS INITIAL.
    IF NOT ( iv_clow CA '*+' ).
      " Guard case-sensitive values (ABAP CP is case-insensitive) and escape '#' (literal in SAP auth)
      DATA(lv_cp_pat) = CONV string( iv_ilow ).
      REPLACE ALL OCCURRENCES OF '#' IN lv_cp_pat WITH '##'.
      IF iv_clow = to_upper( CONV string( iv_clow ) )
         AND iv_ilow = to_upper( CONV string( iv_ilow ) )
         AND CONV string( iv_clow ) CP lv_cp_pat.
        ev_cov = abap_true.
      ENDIF.
    ELSE.
      " Only a pure trailing-prefix wildcard (e.g. 'Z*') safely covers a narrower pattern (e.g. 'ZFI*')
      DATA(lv_ipat) = CONV string( iv_ilow ).
      DATA(lv_ilen) = strlen( lv_ipat ).
      IF lv_ilen > 1 AND substring( val = lv_ipat off = lv_ilen - 1 len = 1 ) = '*'.
        DATA(lv_ipfx) = substring( val = lv_ipat off = 0 len = lv_ilen - 1 ).
        IF NOT ( lv_ipfx CA '*+' ).
          DATA(lv_cpat) = CONV string( iv_clow ).
          IF strlen( lv_cpat ) >= strlen( lv_ipfx )
             AND substring( val = lv_cpat off = 0 len = strlen( lv_ipfx ) ) = lv_ipfx.
            ev_cov = abap_true.
          ENDIF.
        ENDIF.
      ENDIF.
    ENDIF.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form field_vals_equal
*&---------------------------------------------------------------------*
FORM field_vals_equal USING    it_v1 TYPE ty_t_val_pair
                               it_v2 TYPE ty_t_val_pair
                      CHANGING ev_eq TYPE abap_bool.
  ev_eq = abap_false.
  IF lines( it_v1 ) <> lines( it_v2 ).
    RETURN.
  ENDIF.
  LOOP AT it_v1 INTO DATA(ls_1).
    READ TABLE it_v2 WITH KEY low = ls_1-low high = ls_1-high TRANSPORTING NO FIELDS.
    IF sy-subrc <> 0.
      RETURN.
    ENDIF.
  ENDLOOP.
  ev_eq = abap_true.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form field_vals_covers
*&---------------------------------------------------------------------*
FORM field_vals_covers USING    it_sup TYPE ty_t_val_pair
                                it_sub TYPE ty_t_val_pair
                       CHANGING ev_cov TYPE abap_bool.
  DATA lv_one_cov TYPE abap_bool.
  ev_cov = abap_false.
  IF it_sub IS INITIAL.
    IF it_sup IS INITIAL OR line_exists( it_sup[ low = '*' high = space ] ).
      ev_cov = abap_true.
    ENDIF.
    RETURN.
  ENDIF.
  IF it_sup IS INITIAL.
    RETURN.
  ENDIF.
  LOOP AT it_sub INTO DATA(ls_sub).
    lv_one_cov = abap_false.
    LOOP AT it_sup INTO DATA(ls_sup).
      PERFORM val_covers USING ls_sup-low ls_sup-high ls_sub-low ls_sub-high
                         CHANGING lv_one_cov.
      IF lv_one_cov = abap_true.
        EXIT.
      ENDIF.
    ENDLOOP.
    IF lv_one_cov = abap_false.
      RETURN.
    ENDIF.
  ENDLOOP.
  ev_cov = abap_true.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form simplify_field_vals
*&---------------------------------------------------------------------*
FORM simplify_field_vals CHANGING ct_vals TYPE ty_t_val_pair.
  DATA: lt_out  TYPE ty_t_val_pair,
        lv_i    TYPE i,
        lv_j    TYPE i,
        lv_cnt  TYPE i,
        lv_c_ji TYPE abap_bool,
        lv_c_ij TYPE abap_bool,
        lv_drop TYPE abap_bool.

  SORT ct_vals BY low high.
  DELETE ADJACENT DUPLICATES FROM ct_vals COMPARING low high.

  lv_cnt = lines( ct_vals ).
  IF lv_cnt <= 1.
    RETURN.
  ENDIF.

  DO lv_cnt TIMES.
    lv_i = sy-index.
    READ TABLE ct_vals INTO DATA(ls_i) INDEX lv_i.
    IF ls_i-low CP '$*'.
      APPEND ls_i TO lt_out.
      CONTINUE.
    ENDIF.
    lv_drop = abap_false.
    DO lv_cnt TIMES.
      lv_j = sy-index.
      IF lv_j = lv_i.
        CONTINUE.
      ENDIF.
      READ TABLE ct_vals INTO DATA(ls_j) INDEX lv_j.
      IF ls_j-low CP '$*'.
        CONTINUE.
      ENDIF.
      PERFORM val_covers USING ls_j-low ls_j-high ls_i-low ls_i-high CHANGING lv_c_ji.
      IF lv_c_ji = abap_true.
        PERFORM val_covers USING ls_i-low ls_i-high ls_j-low ls_j-high CHANGING lv_c_ij.
        IF lv_c_ij = abap_false.
          lv_drop = abap_true.
          EXIT.
        ENDIF.
      ENDIF.
    ENDDO.
    IF lv_drop = abap_false.
      APPEND ls_i TO lt_out.
    ENDIF.
  ENDDO.
  ct_vals = lt_out.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form inst_covers
*&---------------------------------------------------------------------*
FORM inst_covers USING    is_sup TYPE ty_obj_inst
                          is_sub TYPE ty_obj_inst
                 CHANGING ev_cov TYPE abap_bool.
  DATA lv_fcov TYPE abap_bool.
  ev_cov = abap_false.
  IF lines( is_sup-fields ) <> lines( is_sub-fields ) OR is_sup-fields IS INITIAL.
    RETURN.
  ENDIF.
  LOOP AT is_sub-fields INTO DATA(ls_fsub).
    READ TABLE is_sup-fields INTO DATA(ls_fsup) WITH KEY field = ls_fsub-field.
    IF sy-subrc <> 0.
      RETURN.
    ENDIF.
    PERFORM field_vals_covers USING ls_fsup-vals ls_fsub-vals CHANGING lv_fcov.
    IF lv_fcov = abap_false.
      RETURN.
    ENDIF.
  ENDLOOP.
  ev_cov = abap_true.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form can_merge_one_diff_field
*&---------------------------------------------------------------------*
FORM can_merge_one_diff_field USING    iv_object   TYPE xuobject
                                       is_a        TYPE ty_obj_inst
                                       is_b        TYPE ty_obj_inst
                              CHANGING ev_can      TYPE abap_bool
                                       ev_diff_fld TYPE xufield.
  DATA: lv_diff_cnt TYPE i,
        lv_cand_fld TYPE xufield,
        lv_eq       TYPE abap_bool,
        ls_diff_a   TYPE ty_inst_fld,
        ls_diff_b   TYPE ty_inst_fld.

  CLEAR: ev_can, ev_diff_fld.

  IF iv_object = 'S_TCODE'
     AND ( ( is_a-orig_mod = 'S' AND is_b-orig_mod = 'U' )
           OR ( is_a-orig_mod = 'U' AND is_b-orig_mod = 'S' ) ).
    RETURN.
  ENDIF.

  IF lines( is_a-fields ) <> lines( is_b-fields ) OR is_a-fields IS INITIAL.
    RETURN.
  ENDIF.

  LOOP AT is_a-fields INTO DATA(ls_fa).
    READ TABLE is_b-fields INTO DATA(ls_fb) WITH KEY field = ls_fa-field.
    IF sy-subrc <> 0.
      RETURN.
    ENDIF.
    PERFORM field_vals_equal USING ls_fa-vals ls_fb-vals CHANGING lv_eq.
    IF lv_eq = abap_false.
      lv_diff_cnt = lv_diff_cnt + 1.
      IF lv_diff_cnt > 1.
        RETURN.
      ENDIF.
      lv_cand_fld = ls_fa-field.
      ls_diff_a   = ls_fa.
      ls_diff_b   = ls_fb.
    ENDIF.
  ENDLOOP.

  IF lv_diff_cnt <> 1.
    RETURN.
  ENDIF.

  IF ls_diff_a-vals IS INITIAL OR ls_diff_b-vals IS INITIAL.
    RETURN.
  ENDIF.

  LOOP AT ls_diff_a-vals INTO DATA(ls_va) WHERE low CP '$*'.
    RETURN.
  ENDLOOP.
  LOOP AT ls_diff_b-vals INTO DATA(ls_vb) WHERE low CP '$*'.
    RETURN.
  ENDLOOP.

  ev_can      = abap_true.
  ev_diff_fld = lv_cand_fld.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form get_inst_rank
*&---------------------------------------------------------------------*
FORM get_inst_rank USING    is_inst TYPE ty_obj_inst
                   CHANGING ev_rank TYPE i.
  IF is_inst-is_new = abap_true.
    ev_rank = 99.
    RETURN.
  ENDIF.
  IF is_inst-orig_mod = 'S' AND is_inst-touched = abap_false.
    ev_rank = 1.
    RETURN.
  ENDIF.
  ev_rank = SWITCH #( is_inst-orig_mod
    WHEN 'S' THEN 2
    WHEN 'G' THEN 3
    WHEN 'M' THEN 4
    WHEN 'U' THEN 5
    ELSE 6 ).
ENDFORM.

*&---------------------------------------------------------------------*
*& Form load_object_instances
*&---------------------------------------------------------------------*
FORM load_object_instances USING    iv_object TYPE xuobject
                                    it_pt1250 TYPE ty_t_pt1250
                                    it_pt1251 TYPE ty_t_pt1251
                           CHANGING et_insts  TYPE ty_t_obj_inst.
  DATA: lt_hdrs  TYPE ty_t_pt1250,
        lt_flds  TYPE STANDARD TABLE OF xufield,
        ls_inst  TYPE ty_obj_inst,
        ls_fld   TYPE ty_inst_fld,
        lv_all_s TYPE abap_bool.

  CLEAR et_insts.

  LOOP AT it_pt1250 INTO DATA(ls_h)
    WHERE object = iv_object AND deleted = space AND copied <> 'I'.
    READ TABLE lt_hdrs WITH KEY auth = ls_h-auth TRANSPORTING NO FIELDS.
    IF sy-subrc <> 0.
      APPEND ls_h TO lt_hdrs.
    ENDIF.
  ENDLOOP.

  LOOP AT lt_hdrs INTO DATA(ls_hdr).
    CLEAR: ls_inst, lt_flds.
    ls_inst-auth     = ls_hdr-auth.
    ls_inst-variant  = ls_hdr-variant.
    ls_inst-orig_mod = ls_hdr-modified.
    ls_inst-orig_neu = ls_hdr-neu.
    ls_inst-atext    = ls_hdr-atext.

    LOOP AT it_pt1251 INTO DATA(ls_p)
      WHERE object = iv_object AND auth = ls_hdr-auth
        AND deleted = space AND copied <> 'I'.
      READ TABLE lt_flds WITH KEY table_line = ls_p-field TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        APPEND ls_p-field TO lt_flds.
      ENDIF.
    ENDLOOP.
    SORT lt_flds.

    LOOP AT lt_flds INTO DATA(lv_f).
      CLEAR ls_fld.
      ls_fld-field = lv_f.
      lv_all_s     = abap_true.
      LOOP AT it_pt1251 INTO DATA(ls_row)
        WHERE object = iv_object AND auth = ls_hdr-auth AND field = lv_f
          AND deleted = space AND copied <> 'I'.
        IF ls_row-low IS NOT INITIAL OR ls_row-high IS NOT INITIAL.
          READ TABLE ls_fld-vals WITH KEY low = ls_row-low high = ls_row-high
            TRANSPORTING NO FIELDS.
          IF sy-subrc <> 0.
            APPEND VALUE ty_val_pair( low = ls_row-low high = ls_row-high ) TO ls_fld-vals.
          ENDIF.
        ENDIF.
        IF ls_row-modified = 'U'.
          ls_fld-has_u = abap_true.
          lv_all_s     = abap_false.
        ELSEIF ls_row-modified = 'M'.
          ls_fld-overrode_s = abap_true.
          lv_all_s          = abap_false.
        ELSEIF ls_row-modified = 'S'.
          IF ls_row-low IS NOT INITIAL OR ls_row-high IS NOT INITIAL.
            ls_fld-overrode_s = abap_true.
          ENDIF.
        ELSE.
          lv_all_s = abap_false.
        ENDIF.
        IF ls_fld-orig_neu IS INITIAL AND ls_row-neu IS NOT INITIAL.
          ls_fld-orig_neu = ls_row-neu.
        ENDIF.
      ENDLOOP.
      SORT ls_fld-vals BY low high.
      ls_fld-orig_vals = ls_fld-vals.
      ls_fld-is_open = xsdbool(
        ls_fld-vals IS INITIAL
        OR ( lines( ls_fld-vals ) = 1
             AND ls_fld-vals[ 1 ]-low = '*'
             AND ls_fld-vals[ 1 ]-high IS INITIAL ) ).
      ls_fld-is_su24 = xsdbool(
        ls_fld-is_open = abap_false
        AND lv_all_s = abap_true
        AND ls_fld-vals IS NOT INITIAL
        AND NOT line_exists( gt_usorg_map[ field = lv_f ] ) ).
      APPEND ls_fld TO ls_inst-fields.
    ENDLOOP.
    APPEND ls_inst TO et_insts.
  ENDLOOP.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form consolidate_object_instances
*&---------------------------------------------------------------------*
FORM consolidate_object_instances USING    iv_object TYPE xuobject
                                  CHANGING ct_insts  TYPE ty_t_obj_inst.
  DATA: lv_changed  TYPE abap_bool,
        lv_n        TYPE i,
        lv_i        TYPE i,
        lv_j        TYPE i,
        lv_keep     TYPE i,
        lv_drop     TYPE i,
        lv_ri       TYPE i,
        lv_rj       TYPE i,
        lv_cov_ij   TYPE abap_bool,
        lv_cov_ji   TYPE abap_bool,
        lv_can_m    TYPE abap_bool,
        lv_diff_fld TYPE xufield,
        lv_feq      TYPE abap_bool,
        ls_nf       TYPE ty_inst_fld,
        ls_dv       TYPE ty_val_pair.

  DO.
    lv_changed = abap_false.
    lv_n = lines( ct_insts ).
    IF lv_n <= 1.
      EXIT.
    ENDIF.

    " Pass 1: Subsumption / Duplicate Elimination
    lv_i = 1.
    WHILE lv_i < lv_n AND lv_changed = abap_false.
      ASSIGN ct_insts[ lv_i ] TO FIELD-SYMBOL(<ls_inst_i>).
      IF <ls_inst_i>-soft_del = abap_false.
        lv_j = lv_i + 1.
        WHILE lv_j <= lv_n AND lv_changed = abap_false.
          ASSIGN ct_insts[ lv_j ] TO FIELD-SYMBOL(<ls_inst_j>).
          IF <ls_inst_j>-soft_del = abap_false.
            PERFORM inst_covers USING <ls_inst_i> <ls_inst_j> CHANGING lv_cov_ij.
            PERFORM inst_covers USING <ls_inst_j> <ls_inst_i> CHANGING lv_cov_ji.
            IF lv_cov_ij = abap_true OR lv_cov_ji = abap_true.
              IF lv_cov_ij = abap_true AND lv_cov_ji = abap_true.
                PERFORM get_inst_rank USING <ls_inst_i> CHANGING lv_ri.
                PERFORM get_inst_rank USING <ls_inst_j> CHANGING lv_rj.
                IF lv_ri <= lv_rj.
                  lv_keep = lv_i.
                  lv_drop = lv_j.
                ELSE.
                  lv_keep = lv_j.
                  lv_drop = lv_i.
                ENDIF.
              ELSEIF lv_cov_ij = abap_true.
                lv_keep = lv_i.
                lv_drop = lv_j.
              ELSE.
                lv_keep = lv_j.
                lv_drop = lv_i.
              ENDIF.

              " Protect untouched concrete non-org SU24 'S' fields (on both 'S' and 'G' instances)
              " from being soft-deleted or overwritten unless lv_keep preserves them as untouched SU24 'S'
              DATA(lv_drop_unprot_su24) = abap_false.
              LOOP AT ct_insts[ lv_drop ]-fields INTO DATA(ls_ds24)
                WHERE is_su24 = abap_true AND changed = abap_false.
                IF ct_insts[ lv_keep ]-is_new = abap_true.
                  lv_drop_unprot_su24 = abap_true.
                  EXIT.
                ENDIF.
                READ TABLE ct_insts[ lv_keep ]-fields INTO DATA(ls_ks24)
                  WITH KEY field = ls_ds24-field.
                IF sy-subrc <> 0 OR ls_ks24-is_su24 = abap_false OR ls_ks24-changed = abap_true.
                  lv_drop_unprot_su24 = abap_true.
                  EXIT.
                ENDIF.
              ENDLOOP.
              IF ( iv_object = 'S_TCODE'
                   AND ct_insts[ lv_drop ]-orig_mod = 'S'
                   AND ct_insts[ lv_keep ]-orig_mod = 'U' )
                 OR lv_drop_unprot_su24 = abap_true.
                lv_j = lv_j + 1.
                CONTINUE.
              ENDIF.

              IF ct_insts[ lv_keep ]-is_new = abap_true
                 AND ct_insts[ lv_drop ]-is_new = abap_false.
                ASSIGN ct_insts[ lv_keep ] TO FIELD-SYMBOL(<ls_src_new>).
                ASSIGN ct_insts[ lv_drop ] TO FIELD-SYMBOL(<ls_dst_old>).
                LOOP AT <ls_src_new>-fields INTO ls_nf.
                  READ TABLE <ls_dst_old>-fields ASSIGNING FIELD-SYMBOL(<ls_df>)
                    WITH KEY field = ls_nf-field.
                  IF sy-subrc = 0.
                    PERFORM field_vals_equal USING <ls_df>-vals ls_nf-vals CHANGING lv_feq.
                    IF lv_feq = abap_false.
                      <ls_df>-vals    = ls_nf-vals.
                      <ls_df>-changed = abap_true.
                      <ls_dst_old>-touched = abap_true.
                    ENDIF.
                  ENDIF.
                ENDLOOP.
                DELETE ct_insts INDEX lv_keep.
              ELSEIF ct_insts[ lv_drop ]-is_new = abap_true.
                DELETE ct_insts INDEX lv_drop.
              ELSE.
                ASSIGN ct_insts[ lv_drop ] TO FIELD-SYMBOL(<ls_drop1>).
                <ls_drop1>-soft_del    = abap_true.
                <ls_drop1>-merged_into = ct_insts[ lv_keep ]-auth.
              ENDIF.
              lv_changed = abap_true.
            ENDIF.
          ENDIF.
          lv_j = lv_j + 1.
        ENDWHILE.
      ENDIF.
      lv_i = lv_i + 1.
    ENDWHILE.

    IF lv_changed = abap_true.
      CONTINUE.
    ENDIF.

    " Pass 2: Single-Field Lossless Factorization
    lv_i = 1.
    WHILE lv_i < lv_n AND lv_changed = abap_false.
      ASSIGN ct_insts[ lv_i ] TO <ls_inst_i>.
      IF <ls_inst_i>-soft_del = abap_false.
        lv_j = lv_i + 1.
        WHILE lv_j <= lv_n AND lv_changed = abap_false.
          ASSIGN ct_insts[ lv_j ] TO <ls_inst_j>.
          IF <ls_inst_j>-soft_del = abap_false.
            PERFORM can_merge_one_diff_field USING    iv_object <ls_inst_i> <ls_inst_j>
                                             CHANGING lv_can_m lv_diff_fld.
            IF lv_can_m = abap_true.
              PERFORM get_inst_rank USING <ls_inst_i> CHANGING lv_ri.
              PERFORM get_inst_rank USING <ls_inst_j> CHANGING lv_rj.
              IF lv_ri <= lv_rj.
                lv_keep = lv_i.
                lv_drop = lv_j.
              ELSE.
                lv_keep = lv_j.
                lv_drop = lv_i.
              ENDIF.

              ASSIGN ct_insts[ lv_keep ] TO FIELD-SYMBOL(<ls_keep2>).
              ASSIGN ct_insts[ lv_drop ] TO FIELD-SYMBOL(<ls_drop2>).
              READ TABLE <ls_keep2>-fields ASSIGNING FIELD-SYMBOL(<ls_kf>)
                WITH KEY field = lv_diff_fld.
              DATA(lv_kf_rc) = sy-subrc.
              READ TABLE <ls_drop2>-fields ASSIGNING FIELD-SYMBOL(<ls_df2>)
                WITH KEY field = lv_diff_fld.
              DATA(lv_df2_rc) = sy-subrc.
              " Never mutate a concrete SU24 'S' field (on 'S' or 'G' instances) or soft-delete an
              " instance carrying untouched SU24 'S' fields not preserved on <ls_keep2>
              DATA(lv_drop2_unprot_su24) = abap_false.
              LOOP AT <ls_drop2>-fields INTO DATA(ls_d2s24)
                WHERE is_su24 = abap_true AND changed = abap_false.
                READ TABLE <ls_keep2>-fields INTO DATA(ls_k2s24)
                  WITH KEY field = ls_d2s24-field.
                IF sy-subrc <> 0 OR ls_k2s24-is_su24 = abap_false OR ls_k2s24-changed = abap_true.
                  lv_drop2_unprot_su24 = abap_true.
                  EXIT.
                ENDIF.
              ENDLOOP.
              IF ( lv_kf_rc = 0 AND <ls_kf> IS ASSIGNED AND <ls_kf>-is_su24 = abap_true )
                 OR ( lv_df2_rc = 0 AND <ls_df2> IS ASSIGNED AND <ls_df2>-is_su24 = abap_true )
                 OR lv_drop2_unprot_su24 = abap_true.
                lv_j = lv_j + 1.
                CONTINUE.
              ENDIF.
              IF lv_kf_rc = 0 AND lv_df2_rc = 0 AND <ls_kf> IS ASSIGNED AND <ls_df2> IS ASSIGNED.
                LOOP AT <ls_df2>-vals INTO ls_dv.
                  APPEND ls_dv TO <ls_kf>-vals.
                ENDLOOP.
                PERFORM simplify_field_vals CHANGING <ls_kf>-vals.
                <ls_kf>-changed   = abap_true.
                <ls_keep2>-touched = abap_true.
              ENDIF.

              IF <ls_drop2>-is_new = abap_true.
                DELETE ct_insts INDEX lv_drop.
              ELSE.
                <ls_drop2>-soft_del    = abap_true.
                <ls_drop2>-merged_into = <ls_keep2>-auth.
              ENDIF.
              lv_changed = abap_true.
            ENDIF.
          ENDIF.
          lv_j = lv_j + 1.
        ENDWHILE.
      ENDIF.
      lv_i = lv_i + 1.
    ENDWHILE.

    IF lv_changed = abap_false.
      EXIT.
    ENDIF.
  ENDDO.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form alloc_new_auth_slot
*&---------------------------------------------------------------------*
FORM alloc_new_auth_slot USING    it_pt1250 TYPE ty_t_pt1250
                         CHANGING ev_auth   TYPE xuauth.
  DATA lv_cnt TYPE i VALUE 0.
  CLEAR ev_auth.
  DO 999 TIMES.
    IF lv_cnt < 100.
      ev_auth = |__________{ lv_cnt WIDTH = 2 ALIGN = RIGHT PAD = '0' }|.
    ELSE.
      ev_auth = |________{ lv_cnt WIDTH = 4 ALIGN = RIGHT PAD = '0' }|.
    ENDIF.
    READ TABLE it_pt1250 TRANSPORTING NO FIELDS WITH KEY auth = ev_auth.
    IF sy-subrc <> 0.
      RETURN.
    ENDIF.
    lv_cnt = lv_cnt + 1.
  ENDDO.
  CLEAR ev_auth.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form check_s_start_combo_auth
*&---------------------------------------------------------------------*
FORM check_s_start_combo_auth USING    it_flds  TYPE ty_t_inst_fld
                              CHANGING cv_abort TYPE abap_bool
                                       cv_msg   TYPE string.
  DATA: lt_p  TYPE STANDARD TABLE OF xuval,
        lt_t  TYPE STANDARD TABLE OF xuval,
        lt_n  TYPE STANDARD TABLE OF xuval,
        lv_rc TYPE sysubrc,
        lv_lo TYPE xuval,
        lv_hi TYPE xuval,
        lv_c  TYPE xuval.

  CLEAR: cv_abort, cv_msg.

  AUTHORITY-CHECK OBJECT 'S_USER_STA'
    ID 'AUTHPGMID'  DUMMY
    ID 'AUTHOBJTYP' DUMMY
    ID 'AUTHOBJNAM' DUMMY.
  IF sy-subrc <> 0.
    cv_abort = abap_true.
    cv_msg   = 'No authorization (S_USER_STA) for S_START.'.
    RETURN.
  ENDIF.

  LOOP AT it_flds INTO DATA(ls_f).
    LOOP AT ls_f-vals INTO DATA(ls_v).
      IF ( ls_v-low IS INITIAL OR ls_v-low = '-1' OR ls_v-low = '$'
           OR ls_v-low = ''' ''' OR ls_v-low = '''''' )
         AND ls_v-high IS INITIAL.
        CONTINUE.
      ENDIF.
      lv_lo = COND xuval( WHEN ls_v-low = ''' ''' OR ls_v-low = '''''' THEN space ELSE ls_v-low ).
      lv_hi = COND xuval( WHEN ls_v-high = ''' ''' OR ls_v-high = '''''' THEN space ELSE ls_v-high ).
      lv_c  = COND xuval( WHEN ls_v-high IS NOT INITIAL AND lv_hi <> lv_lo THEN '*' ELSE lv_lo ).
      IF lv_c IS INITIAL.
        CONTINUE.
      ENDIF.
      CASE ls_f-field.
        WHEN 'AUTHPGMID'.  APPEND lv_c TO lt_p.
        WHEN 'AUTHOBJTYP'. APPEND lv_c TO lt_t.
        WHEN 'AUTHOBJNAM'. APPEND lv_c TO lt_n.
      ENDCASE.
    ENDLOOP.
  ENDLOOP.

  IF lt_p IS INITIAL. APPEND space TO lt_p. ENDIF.
  IF lt_t IS INITIAL. APPEND space TO lt_t. ENDIF.
  IF lt_n IS INITIAL. APPEND space TO lt_n. ENDIF.

  LOOP AT lt_p INTO DATA(lv_p).
    LOOP AT lt_t INTO DATA(lv_t).
      LOOP AT lt_n INTO DATA(lv_n).
        PERFORM exec_s_user_sta_check USING lv_p lv_t lv_n CHANGING lv_rc.
        IF lv_rc <> 0.
          cv_abort = abap_true.
          cv_msg   = |No authorization (S_USER_STA) for S_START [{ lv_p }/{ lv_t }/{ lv_n }].|.
          RETURN.
        ENDIF.
      ENDLOOP.
    ENDLOOP.
  ENDLOOP.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form verify_auto_group_auth
*&---------------------------------------------------------------------*
FORM verify_auto_group_auth USING    iv_object TYPE xuobject
                                     it_insts  TYPE ty_t_obj_inst
                            CHANGING cv_abort  TYPE abap_bool
                                     cv_msg    TYPE string.
  DATA: ls_surv     TYPE ty_obj_inst,
        lv_hops     TYPE i,
        lv_found_sv TYPE abap_bool,
        lt_one_sub  TYPE ty_t_val_pair,
        lv_cov_one  TYPE abap_bool,
        lv_eq       TYPE abap_bool,
        lv_any_chg  TYPE abap_bool,
        lt_orig_f   TYPE ty_t_inst_fld,
        ls_of_row   TYPE ty_inst_fld,
        lv_rem_s    TYPE abap_bool.

  CLEAR: cv_abort, cv_msg.

  LOOP AT it_insts INTO DATA(ls_inst).
    IF ls_inst-soft_del = abap_true AND ls_inst-is_new = abap_false.
      " Trace final active survivor (follows transitive consolidation chains)
      READ TABLE it_insts INTO ls_surv WITH KEY auth = ls_inst-merged_into.
      IF sy-subrc <> 0.
        CONTINUE.
      ENDIF.
      lv_hops = lines( it_insts ).
      lv_found_sv = abap_true.
      WHILE ls_surv-soft_del = abap_true AND lv_hops > 0.
        READ TABLE it_insts INTO ls_surv WITH KEY auth = ls_surv-merged_into.
        IF sy-subrc <> 0.
          lv_found_sv = abap_false.
          EXIT.
        ENDIF.
        lv_hops = lv_hops - 1.
      ENDWHILE.
      IF lv_found_sv = abap_false OR ls_surv-soft_del = abap_true.
        CONTINUE.
      ENDIF.

      lv_rem_s = abap_false.
      LOOP AT ls_inst-fields INTO DATA(ls_fd) WHERE NOT ( field IS INITIAL ).
        IF line_exists( gt_usorg_map[ field = ls_fd-field ] ).
          CONTINUE.
        ENDIF.
        READ TABLE ls_surv-fields INTO DATA(ls_sfd) WITH KEY field = ls_fd-field.
        LOOP AT ls_fd-orig_vals INTO DATA(ls_ovd)
          WHERE ( low IS NOT INITIAL OR high IS NOT INITIAL )
            AND low <> '-1' AND low <> '$'.
          CLEAR lt_one_sub.
          APPEND ls_ovd TO lt_one_sub.
          lv_cov_one = abap_false.
          IF ls_sfd-field = ls_fd-field.
            PERFORM field_vals_covers USING ls_sfd-vals lt_one_sub CHANGING lv_cov_one.
          ENDIF.
          IF lv_cov_one = abap_false.
            IF iv_object = 'S_START'.
              lv_rem_s = abap_true.
            ELSE.
              PERFORM check_obj_val_auth USING    iv_object ls_fd-field ls_ovd-low ls_ovd-high
                                         CHANGING cv_abort cv_msg.
              IF cv_abort = abap_true.
                RETURN.
              ENDIF.
            ENDIF.
          ENDIF.
        ENDLOOP.
      ENDLOOP.
      IF iv_object = 'S_START' AND lv_rem_s = abap_true.
        CLEAR lt_orig_f.
        LOOP AT ls_inst-fields INTO DATA(ls_so_f).
          ls_of_row = ls_so_f.
          ls_of_row-vals = ls_so_f-orig_vals.
          APPEND ls_of_row TO lt_orig_f.
        ENDLOOP.
        PERFORM check_s_start_combo_auth USING lt_orig_f CHANGING cv_abort cv_msg.
        IF cv_abort = abap_true.
          RETURN.
        ENDIF.
      ENDIF.

    ELSEIF ls_inst-is_new = abap_true AND ls_inst-soft_del = abap_false.
      IF iv_object = 'S_START'.
        PERFORM check_s_start_combo_auth USING ls_inst-fields CHANGING cv_abort cv_msg.
        IF cv_abort = abap_true.
          RETURN.
        ENDIF.
      ELSE.
        LOOP AT ls_inst-fields INTO DATA(ls_fn).
          IF line_exists( gt_usorg_map[ field = ls_fn-field ] ).
            CONTINUE.
          ENDIF.
          LOOP AT ls_fn-vals INTO DATA(ls_vn)
            WHERE ( low IS NOT INITIAL OR high IS NOT INITIAL ).
            PERFORM check_obj_val_auth USING    iv_object ls_fn-field ls_vn-low ls_vn-high
                                       CHANGING cv_abort cv_msg.
            IF cv_abort = abap_true.
              RETURN.
            ENDIF.
          ENDLOOP.
        ENDLOOP.
      ENDIF.

    ELSEIF ls_inst-soft_del = abap_false.
      lv_any_chg = abap_false.
      LOOP AT ls_inst-fields INTO DATA(ls_fs).
        IF line_exists( gt_usorg_map[ field = ls_fs-field ] ).
          CONTINUE.
        ENDIF.
        PERFORM field_vals_equal USING ls_fs-orig_vals ls_fs-vals CHANGING lv_eq.
        IF lv_eq = abap_false.
          lv_any_chg = abap_true.
          IF iv_object <> 'S_START'.
            LOOP AT ls_fs-vals INTO DATA(ls_va2).
              READ TABLE ls_fs-orig_vals WITH KEY low = ls_va2-low high = ls_va2-high
                TRANSPORTING NO FIELDS.
              IF sy-subrc <> 0.
                PERFORM check_obj_val_auth USING    iv_object ls_fs-field ls_va2-low ls_va2-high
                                           CHANGING cv_abort cv_msg.
                IF cv_abort = abap_true.
                  RETURN.
                ENDIF.
              ENDIF.
            ENDLOOP.
            LOOP AT ls_fs-orig_vals INTO DATA(ls_vr2)
              WHERE ( low IS NOT INITIAL OR high IS NOT INITIAL )
                AND low <> '-1' AND low <> '$'.
              READ TABLE ls_fs-vals WITH KEY low = ls_vr2-low high = ls_vr2-high
                TRANSPORTING NO FIELDS.
              IF sy-subrc <> 0.
                PERFORM check_obj_val_auth USING    iv_object ls_fs-field ls_vr2-low ls_vr2-high
                                           CHANGING cv_abort cv_msg.
                IF cv_abort = abap_true.
                  RETURN.
                ENDIF.
              ENDIF.
            ENDLOOP.
          ENDIF.
        ENDIF.
      ENDLOOP.
      IF iv_object = 'S_START' AND lv_any_chg = abap_true.
        PERFORM check_s_start_combo_auth USING ls_inst-fields CHANGING cv_abort cv_msg.
        IF cv_abort = abap_true.
          RETURN.
        ENDIF.
        CLEAR lt_orig_f.
        LOOP AT ls_inst-fields INTO DATA(ls_so_f2).
          ls_of_row = ls_so_f2.
          ls_of_row-vals = ls_so_f2-orig_vals.
          APPEND ls_of_row TO lt_orig_f.
        ENDLOOP.
        PERFORM check_s_start_combo_auth USING lt_orig_f CHANGING cv_abort cv_msg.
        IF cv_abort = abap_true.
          RETURN.
        ENDIF.
      ENDIF.
    ENDIF.
  ENDLOOP.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form apply_auto_group_changes
*&---------------------------------------------------------------------*
FORM apply_auto_group_changes USING    iv_object   TYPE xuobject
                                       it_insts    TYPE ty_t_obj_inst
                                       it_csv_flds TYPE ty_t_csv_fld_vals
                                       iv_cov_note TYPE string
                              CHANGING ct_pt1250   TYPE ty_t_pt1250
                                       ct_pt1251   TYPE ty_t_pt1251
                                       cv_mod1250  TYPE abap_bool
                                       cv_upd_cnt  TYPE i
                                       cv_upd_det  TYPE string
                                       cv_cons_cnt TYPE i
                                       cv_cons_det TYPE string
                                       cv_inst_det TYPE string
                                       cv_cov_det  TYPE string
                                       cv_abort    TYPE abap_bool
                                       cv_msg      TYPE string.
  TYPES: BEGIN OF ty_upd_fld_disp,
           field    TYPE xufield,
           disp_val TYPE string,
         END OF ty_upd_fld_disp.

  DATA: lt_upd_flds     TYPE STANDARD TABLE OF ty_upd_fld_disp WITH DEFAULT KEY,
        lt_orig_rows    TYPE ty_t_pt1251,
        lv_obj_cons_cnt TYPE i,
        lv_eq           TYPE abap_bool,
        lv_fld_mod      TYPE char1,
        ls_tmpl         TYPE pt1251,
        ls_new_51       TYPE pt1251,
        lv_new_auth     TYPE xuauth,
        lv_atext        TYPE pt1250-atext,
        lv_old_txt      TYPE string,
        lv_new_txt      TYPE string,
        lv_one_txt      TYPE string,
        lv_first_disp   TYPE string,
        lv_new_det      TYPE string,
        lv_cons_one     TYPE string.

  CLEAR: cv_abort, cv_msg.

  LOOP AT it_insts INTO DATA(ls_inst).
    IF ls_inst-soft_del = abap_true AND ls_inst-is_new = abap_false.
      LOOP AT ct_pt1250 ASSIGNING FIELD-SYMBOL(<ls_d50>)
        WHERE object = iv_object AND auth = ls_inst-auth
          AND deleted = space AND copied <> 'I'.
        <ls_d50>-deleted = 'X'.
        cv_mod1250 = abap_true.
      ENDLOOP.
      LOOP AT ct_pt1251 ASSIGNING FIELD-SYMBOL(<ls_d51>)
        WHERE object = iv_object AND auth = ls_inst-auth
          AND deleted = space AND copied <> 'I'.
        <ls_d51>-deleted = 'X'.
      ENDLOOP.
      lv_obj_cons_cnt = lv_obj_cons_cnt + 1.
      cv_cons_cnt = cv_cons_cnt + 1.
      IF strlen( cv_cons_det ) < 250.
        lv_cons_one = |{ iv_object }/{ ls_inst-auth }->{ ls_inst-merged_into }|.
        cv_cons_det = COND #( WHEN cv_cons_det IS INITIAL THEN lv_cons_one
                              ELSE |{ cv_cons_det }; { lv_cons_one }| ).
      ENDIF.

    ELSEIF ls_inst-is_new = abap_true AND ls_inst-soft_del = abap_false.
      PERFORM alloc_new_auth_slot USING ct_pt1250 CHANGING lv_new_auth.
      IF lv_new_auth IS INITIAL.
        cv_abort = abap_true.
        cv_msg   = |Cannot allocate new AGR_1250-AUTH slot for object { iv_object }.|.
        RETURN.
      ENDIF.
      lv_atext = ls_inst-atext.
      IF lv_atext IS INITIAL.
        SELECT SINGLE ttext FROM tobjt
          WHERE langu = @sy-langu AND object = @iv_object
          INTO @lv_atext.
        IF sy-subrc <> 0.
          SELECT SINGLE ttext FROM tobjt
            WHERE langu = 'E' AND object = @iv_object
            INTO @lv_atext.
        ENDIF.
      ENDIF.
      APPEND VALUE pt1250(
        object   = iv_object
        auth     = lv_new_auth
        variant  = ls_inst-variant
        modified = 'U'
        copied   = space
        neu      = 'O'
        deleted  = space
        atext    = lv_atext
      ) TO ct_pt1250.
      cv_mod1250 = abap_true.

      CLEAR lv_new_det.
      LOOP AT ls_inst-fields INTO DATA(ls_nf).
        IF ls_nf-vals IS INITIAL.
          APPEND VALUE pt1251(
            object   = iv_object
            auth     = lv_new_auth
            variant  = ls_inst-variant
            field    = ls_nf-field
            modified = 'U'
            copied   = space
            neu      = 'O'
            deleted  = space
          ) TO ct_pt1251.
        ELSE.
          CLEAR lv_new_txt.
          LOOP AT ls_nf-vals INTO DATA(ls_nv).
            APPEND VALUE pt1251(
              object   = iv_object
              auth     = lv_new_auth
              variant  = ls_inst-variant
              field    = ls_nf-field
              low      = ls_nv-low
              high     = ls_nv-high
              modified = COND char1(
                WHEN line_exists( gt_usorg_map[ field = ls_nf-field ] ) AND ls_nv-low CP '$*'
                THEN 'S' ELSE 'U' )
              copied   = space
              neu      = 'O'
              deleted  = space
            ) TO ct_pt1251.
            lv_one_txt = COND #( WHEN ls_nv-high IS NOT INITIAL
                                 THEN |{ ls_nv-low }-{ ls_nv-high }|
                                 ELSE |{ ls_nv-low }| ).
            lv_new_txt = COND #( WHEN lv_new_txt IS INITIAL THEN lv_one_txt
                                 ELSE |{ lv_new_txt },{ lv_one_txt }| ).
          ENDLOOP.
          IF line_exists( it_csv_flds[ field = ls_nf-field ] ).
            lv_new_det = COND #( WHEN lv_new_det IS INITIAL THEN |{ ls_nf-field }={ lv_new_txt }|
                                 ELSE |{ lv_new_det }, { ls_nf-field }={ lv_new_txt }| ).
            READ TABLE lt_upd_flds WITH KEY field = ls_nf-field TRANSPORTING NO FIELDS.
            IF sy-subrc <> 0.
              READ TABLE ls_nf-vals INTO DATA(ls_nv1) INDEX 1.
              lv_first_disp = COND #( WHEN ls_nv1-high IS NOT INITIAL
                                      THEN |{ ls_nv1-low }-{ ls_nv1-high }|
                                      ELSE |{ ls_nv1-low }| ).
              APPEND VALUE ty_upd_fld_disp( field = ls_nf-field disp_val = lv_first_disp )
                TO lt_upd_flds.
            ENDIF.
          ENDIF.
        ENDIF.
      ENDLOOP.
      IF lv_new_det IS NOT INITIAL AND strlen( cv_inst_det ) < 400.
        DATA(lv_new_note) = |{ iv_object }/{ lv_new_auth }(NEW) { lv_new_det }|.
        cv_inst_det = COND #( WHEN cv_inst_det IS INITIAL THEN lv_new_note
                              ELSE |{ cv_inst_det }; { lv_new_note }| ).
      ENDIF.

    ELSEIF ls_inst-soft_del = abap_false.
      LOOP AT ls_inst-fields INTO DATA(ls_sf).
        PERFORM field_vals_equal USING ls_sf-orig_vals ls_sf-vals CHANGING lv_eq.
        IF lv_eq = abap_true.
          CONTINUE.
        ENDIF.

        CLEAR lt_orig_rows.
        LOOP AT ct_pt1251 INTO DATA(ls_o51)
          WHERE object = iv_object AND auth = ls_inst-auth AND field = ls_sf-field
            AND deleted = space AND copied <> 'I'.
          APPEND ls_o51 TO lt_orig_rows.
        ENDLOOP.
        READ TABLE lt_orig_rows INTO ls_tmpl INDEX 1.
        IF sy-subrc <> 0.
          CONTINUE.
        ENDIF.

        lv_fld_mod = COND char1(
          WHEN ls_sf-has_u = abap_true      THEN 'U'
          WHEN ls_sf-overrode_s = abap_true THEN 'M'
          ELSE 'G' ).
        LOOP AT ct_pt1250 ASSIGNING FIELD-SYMBOL(<ls_a50>)
          WHERE object = iv_object AND auth = ls_inst-auth
            AND deleted = space AND copied <> 'I'.
          IF <ls_a50>-modified = 'U' OR ls_sf-has_u = abap_true.
            lv_fld_mod = 'U'.
            IF <ls_a50>-modified <> 'U'.
              <ls_a50>-modified = 'U'.
              <ls_a50>-neu      = COND #( WHEN <ls_a50>-neu IS NOT INITIAL
                                          THEN <ls_a50>-neu ELSE 'O' ).
              cv_mod1250        = abap_true.
            ENDIF.
          ELSEIF ls_sf-overrode_s = abap_true.
            lv_fld_mod = 'M'.
            IF <ls_a50>-modified <> 'M'.
              <ls_a50>-modified = 'M'.
              <ls_a50>-neu      = COND #( WHEN <ls_a50>-neu IS NOT INITIAL
                                          THEN <ls_a50>-neu ELSE 'O' ).
              cv_mod1250        = abap_true.
            ENDIF.
          ELSE.
            lv_fld_mod = 'G'.
            IF <ls_a50>-modified = 'S'.
              <ls_a50>-modified = 'G'.
              <ls_a50>-neu      = COND #( WHEN <ls_a50>-neu IS NOT INITIAL
                                          THEN <ls_a50>-neu ELSE 'O' ).
              cv_mod1250        = abap_true.
            ENDIF.
          ENDIF.
          EXIT.
        ENDLOOP.

        DELETE ct_pt1251 WHERE object = iv_object AND auth = ls_inst-auth
                           AND field = ls_sf-field
                           AND deleted = space AND copied <> 'I'.
        IF ls_sf-vals IS INITIAL.
          ls_new_51 = ls_tmpl.
          CLEAR: ls_new_51-low, ls_new_51-high.
          ls_new_51-modified = lv_fld_mod.
          ls_new_51-neu      = COND #( WHEN ls_tmpl-neu IS NOT INITIAL THEN ls_tmpl-neu ELSE 'O' ).
          APPEND ls_new_51 TO ct_pt1251.
        ELSE.
          LOOP AT ls_sf-vals INTO DATA(ls_sv).
            ls_new_51 = ls_tmpl.
            ls_new_51-low      = ls_sv-low.
            ls_new_51-high     = ls_sv-high.
            ls_new_51-modified = lv_fld_mod.
            READ TABLE lt_orig_rows INTO DATA(ls_ov_match)
              WITH KEY low = ls_sv-low high = ls_sv-high.
            IF sy-subrc = 0 AND ls_ov_match-neu IS NOT INITIAL.
              ls_new_51-neu = ls_ov_match-neu.
            ELSE.
              ls_new_51-neu = COND #( WHEN ls_tmpl-neu IS NOT INITIAL THEN ls_tmpl-neu ELSE 'O' ).
            ENDIF.
            APPEND ls_new_51 TO ct_pt1251.
          ENDLOOP.
        ENDIF.

        CLEAR: lv_old_txt, lv_new_txt.
        LOOP AT ls_sf-orig_vals INTO DATA(ls_od).
          lv_one_txt = COND #( WHEN ls_od-high IS NOT INITIAL
                               THEN |{ ls_od-low }-{ ls_od-high }|
                               ELSE |{ ls_od-low }| ).
          lv_old_txt = COND #( WHEN lv_old_txt IS INITIAL THEN lv_one_txt
                               ELSE |{ lv_old_txt },{ lv_one_txt }| ).
        ENDLOOP.
        IF lv_old_txt IS INITIAL.
          lv_old_txt = '(open)'.
        ENDIF.
        LOOP AT ls_sf-vals INTO DATA(ls_nd).
          lv_one_txt = COND #( WHEN ls_nd-high IS NOT INITIAL
                               THEN |{ ls_nd-low }-{ ls_nd-high }|
                               ELSE |{ ls_nd-low }| ).
          lv_new_txt = COND #( WHEN lv_new_txt IS INITIAL THEN lv_one_txt
                               ELSE |{ lv_new_txt },{ lv_one_txt }| ).
        ENDLOOP.
        IF strlen( cv_inst_det ) < 400.
          DATA(lv_ch_note) = |{ iv_object }/{ ls_inst-auth } { ls_sf-field }: { lv_old_txt } -> { lv_new_txt }|.
          cv_inst_det = COND #( WHEN cv_inst_det IS INITIAL THEN lv_ch_note
                                ELSE |{ cv_inst_det }; { lv_ch_note }| ).
        ENDIF.

        IF line_exists( it_csv_flds[ field = ls_sf-field ] ).
          READ TABLE lt_upd_flds WITH KEY field = ls_sf-field TRANSPORTING NO FIELDS.
          IF sy-subrc <> 0.
            READ TABLE ls_sf-vals INTO DATA(ls_sv1) INDEX 1.
            lv_first_disp = COND #( WHEN ls_sv1-high IS NOT INITIAL
                                    THEN |{ ls_sv1-low }-{ ls_sv1-high }|
                                    ELSE |{ ls_sv1-low }| ).
            APPEND VALUE ty_upd_fld_disp( field = ls_sf-field disp_val = lv_first_disp )
              TO lt_upd_flds.
          ENDIF.
        ENDIF.
      ENDLOOP.
    ENDIF.
  ENDLOOP.

  LOOP AT lt_upd_flds INTO DATA(ls_uf).
    cv_upd_cnt = cv_upd_cnt + 1.
    IF cv_upd_det IS INITIAL.
      cv_upd_det = |{ iv_object }-{ ls_uf-field }={ ls_uf-disp_val }|.
    ELSEIF strlen( cv_upd_det ) < 150.
      cv_upd_det = |{ cv_upd_det }, { iv_object }-{ ls_uf-field }={ ls_uf-disp_val }|.
    ENDIF.
  ENDLOOP.

  IF lt_upd_flds IS INITIAL AND lv_obj_cons_cnt = 0 AND iv_cov_note IS NOT INITIAL.
    cv_cov_det = COND #( WHEN cv_cov_det IS INITIAL THEN iv_cov_note
                         WHEN strlen( cv_cov_det ) < 200 THEN |{ cv_cov_det }; { iv_cov_note }|
                         ELSE cv_cov_det ).
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form process_object_auto_group
*&---------------------------------------------------------------------*
* Combines CSV values (with blank col 5) and existing role instances,
* protects concrete SU24 ('S') instances when open/non-SU24 exist, runs
* lossless consolidation, verifies SAP authority, and applies updates.
*&---------------------------------------------------------------------*
FORM process_object_auto_group USING    iv_role        TYPE agr_name
                                        iv_object      TYPE xuobject
                                        it_distinct_of TYPE ty_t_obj_fld
                               CHANGING ct_pt1250      TYPE ty_t_pt1250
                                        ct_pt1251      TYPE ty_t_pt1251
                                        cv_mod1250     TYPE abap_bool
                                        cv_upd_cnt     TYPE i
                                        cv_upd_det     TYPE string
                                        cv_skip_cnt    TYPE i
                                        cv_skip_det    TYPE string
                                        cv_cons_cnt    TYPE i
                                        cv_cons_det    TYPE string
                                        cv_prot_det    TYPE string
                                        cv_inst_det    TYPE string
                                        cv_cov_det     TYPE string
                                        cv_abort       TYPE abap_bool
                                        cv_msg         TYPE string.
  DATA: lt_insts       TYPE ty_t_obj_inst,
        lt_csv_flds    TYPE ty_t_csv_fld_vals,
        lt_exp         TYPE ty_t_role_auth,
        ls_csv_f       TYPE ty_csv_fld_vals,
        ls_cand        TYPE ty_obj_inst,
        lv_has_fld     TYPE abap_bool,
        lv_has_nonsu24 TYPE abap_bool,
        lv_all_su24    TYPE abap_bool,
        lv_eq          TYPE abap_bool,
        lv_cov         TYPE abap_bool,
        lv_obj_cov     TYPE abap_bool,
        lv_obj_cov_n   TYPE string,
        lv_best_match  TYPE i,
        lv_match_cnt   TYPE i,
        lv_best_idx    TYPE i,
        lv_all_cov     TYPE abap_bool,
        lv_is_elev_act TYPE abap_bool,
        lv_has_star    TYPE abap_bool.

  CLEAR: cv_abort, cv_msg.

  PERFORM load_object_instances USING iv_object ct_pt1250 ct_pt1251 CHANGING lt_insts.

  " 1. Validate/collect non-org CSV fields present in at least one active instance
  LOOP AT it_distinct_of INTO DATA(ls_dof1)
    WHERE object = iv_object AND auth IS INITIAL.
    IF line_exists( gt_usorg_map[ field = ls_dof1-field ] ).
      cv_skip_cnt = cv_skip_cnt + 1.
      IF cv_skip_det IS INITIAL.
        cv_skip_det = |{ ls_dof1-object }-{ ls_dof1-field }(OrgLvl)|.
      ELSEIF strlen( cv_skip_det ) < 150.
        cv_skip_det = |{ cv_skip_det }, { ls_dof1-object }-{ ls_dof1-field }(OrgLvl)|.
      ENDIF.
      CONTINUE.
    ENDIF.

    lv_has_fld = abap_false.
    LOOP AT lt_insts INTO DATA(ls_i_chk).
      IF line_exists( ls_i_chk-fields[ field = ls_dof1-field ] ).
        lv_has_fld = abap_true.
        EXIT.
      ENDIF.
    ENDLOOP.
    IF lv_has_fld = abap_false.
      " Decision 1(A): blank-cell reset '*' for an object/field not present in this role -> skip silently
      DATA(lv_only_star) = abap_true.
      DATA(lv_has_csv_r) = abap_false.
      LOOP AT gt_role_auths INTO DATA(ls_st_chk)
        WHERE agr_name = iv_role AND object = ls_dof1-object AND field = ls_dof1-field AND auth = space.
        lv_has_csv_r = abap_true.
        IF ls_st_chk-val_low <> '*' OR ls_st_chk-val_high IS NOT INITIAL.
          lv_only_star = abap_false.
          EXIT.
        ENDIF.
      ENDLOOP.
      IF lv_has_csv_r = abap_true AND lv_only_star = abap_true.
        CONTINUE.
      ENDIF.
      cv_skip_cnt = cv_skip_cnt + 1.
      IF cv_skip_det IS INITIAL.
        cv_skip_det = |{ ls_dof1-object }-{ ls_dof1-field }|.
      ELSEIF strlen( cv_skip_det ) < 150.
        cv_skip_det = |{ cv_skip_det }, { ls_dof1-object }-{ ls_dof1-field }|.
      ENDIF.
      CONTINUE.
    ENDIF.

    PERFORM expand_csv_field_vals USING    iv_role iv_object ls_dof1-field space
                                  CHANGING lt_exp cv_skip_cnt cv_skip_det.
    IF lt_exp IS INITIAL.
      CONTINUE.
    ENDIF.

    CLEAR ls_csv_f.
    ls_csv_f-field = ls_dof1-field.
    LOOP AT lt_exp INTO DATA(ls_e).
      READ TABLE ls_csv_f-vals WITH KEY low = ls_e-val_low high = ls_e-val_high
        TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        APPEND VALUE ty_val_pair( low = ls_e-val_low high = ls_e-val_high ) TO ls_csv_f-vals.
      ENDIF.
    ENDLOOP.
    PERFORM simplify_field_vals CHANGING ls_csv_f-vals.
    APPEND ls_csv_f TO lt_csv_flds.
  ENDLOOP.

  IF lt_csv_flds IS INITIAL.
    RETURN.
  ENDIF.

  " 2. Combine CSV values into active instances (Sync vs Append, protecting concrete SU24)
  IF rb_sync = abap_true.
    lv_has_nonsu24 = abap_false.
    LOOP AT lt_insts INTO DATA(ls_chk_s).
      lv_all_su24 = abap_true.
      LOOP AT lt_csv_flds INTO DATA(ls_cf_s).
        READ TABLE ls_chk_s-fields INTO DATA(ls_sf_s) WITH KEY field = ls_cf_s-field.
        IF sy-subrc = 0 AND ls_sf_s-is_su24 = abap_false.
          lv_all_su24 = abap_false.
          EXIT.
        ENDIF.
      ENDLOOP.
      IF lv_all_su24 = abap_false.
        lv_has_nonsu24 = abap_true.
        EXIT.
      ENDIF.
    ENDLOOP.

    LOOP AT lt_insts ASSIGNING FIELD-SYMBOL(<ls_inst_sy>).
      lv_all_su24 = abap_true.
      LOOP AT lt_csv_flds INTO DATA(ls_cf_sy).
        READ TABLE <ls_inst_sy>-fields INTO DATA(ls_sf_sy) WITH KEY field = ls_cf_sy-field.
        IF sy-subrc = 0 AND ls_sf_sy-is_su24 = abap_false.
          lv_all_su24 = abap_false.
          EXIT.
        ENDIF.
      ENDLOOP.
      IF lv_has_nonsu24 = abap_true AND lv_all_su24 = abap_true.
        IF strlen( cv_prot_det ) < 200.
          DATA(lv_prot_one) = |{ iv_object }/{ <ls_inst_sy>-auth }|.
          cv_prot_det = COND #( WHEN cv_prot_det IS INITIAL THEN lv_prot_one
                                ELSE |{ cv_prot_det }; { lv_prot_one }| ).
        ENDIF.
        CONTINUE.
      ENDIF.

      LOOP AT lt_csv_flds INTO DATA(ls_cf_w).
        READ TABLE <ls_inst_sy>-fields ASSIGNING FIELD-SYMBOL(<ls_tf_sy>)
          WITH KEY field = ls_cf_w-field.
        IF sy-subrc = 0.
          PERFORM field_vals_equal USING <ls_tf_sy>-vals ls_cf_w-vals CHANGING lv_eq.
          IF lv_eq = abap_false.
            <ls_tf_sy>-vals    = ls_cf_w-vals.
            <ls_tf_sy>-changed = abap_true.
            <ls_inst_sy>-touched = abap_true.
          ENDIF.
        ENDIF.
      ENDLOOP.
    ENDLOOP.

  ELSE.
    IF lines( lt_csv_flds ) >= 2.
      " Multi-field Append: skip if any existing active instance already covers every CSV field;
      " otherwise create a new candidate and let consolidation merge it if 1-field-adjacent.
      lv_obj_cov = abap_false.
      LOOP AT lt_insts INTO DATA(ls_ex_chk).
        lv_all_cov = abap_true.
        LOOP AT lt_csv_flds INTO DATA(ls_cf_ex).
          READ TABLE ls_ex_chk-fields INTO DATA(ls_sf_ex) WITH KEY field = ls_cf_ex-field.
          IF sy-subrc <> 0.
            lv_all_cov = abap_false.
            EXIT.
          ENDIF.
          PERFORM field_vals_covers USING ls_sf_ex-vals ls_cf_ex-vals CHANGING lv_cov.
          IF lv_cov = abap_false.
            lv_all_cov = abap_false.
            EXIT.
          ENDIF.
        ENDLOOP.
        IF lv_all_cov = abap_true.
          lv_obj_cov   = abap_true.
          lv_obj_cov_n = |{ iv_object } by { ls_ex_chk-auth }|.
          EXIT.
        ENDIF.
      ENDLOOP.

      IF lv_obj_cov = abap_false.
        " Prefer filling an existing open or partially-open SU24 instance where every CSV field
        " is either open (unmaintained) or already matches the CSV value (avoids leaving an open
        " SU24 instance empty for p_star to widen to '*'!)
        " Two-tier selection: prefer an open candidate with NO '*' on omitted non-org fields;
        " fall back to a '*' open candidate when p_star = 'X' or no non-star clone base exists.
        DATA(lv_filled_open)    = abap_false.
        DATA(lv_open_clean_idx) = 0.
        DATA(lv_open_star_idx)  = 0.
        DATA(lv_has_clean_base) = abap_false.
        DATA lv_op_feq TYPE abap_bool.
        LOOP AT lt_insts INTO DATA(ls_open_chk).
          DATA(lv_op_idx) = sy-tabix.
          DATA(lv_open_has_star) = abap_false.
          LOOP AT ls_open_chk-fields INTO DATA(ls_os_op).
            IF line_exists( lt_csv_flds[ field = ls_os_op-field ] )
               OR line_exists( gt_usorg_map[ field = ls_os_op-field ] ).
              CONTINUE.
            ENDIF.
            IF line_exists( ls_os_op-vals[ low = '*' high = space ] ).
              lv_open_has_star = abap_true.
              EXIT.
            ENDIF.
          ENDLOOP.
          IF lv_open_has_star = abap_false.
            lv_has_clean_base = abap_true.
          ENDIF.

          DATA(lv_cand_open)    = abap_true.
          DATA(lv_has_open_fld) = abap_false.
          LOOP AT lt_csv_flds INTO DATA(ls_cf_op).
            READ TABLE ls_open_chk-fields INTO DATA(ls_sf_op) WITH KEY field = ls_cf_op-field.
            IF sy-subrc <> 0.
              lv_cand_open = abap_false.
              EXIT.
            ENDIF.
            IF ls_sf_op-vals IS INITIAL AND ls_sf_op-is_su24 = abap_false.
              lv_has_open_fld = abap_true.
            ELSE.
              CLEAR lv_op_feq.
              PERFORM field_vals_equal USING ls_sf_op-vals ls_cf_op-vals CHANGING lv_op_feq.
              IF lv_op_feq = abap_false.
                lv_cand_open = abap_false.
                EXIT.
              ENDIF.
            ENDIF.
          ENDLOOP.
          IF lv_cand_open = abap_false OR lv_has_open_fld = abap_false.
            CONTINUE.
          ENDIF.
          IF lv_open_has_star = abap_false AND lv_open_clean_idx = 0.
            lv_open_clean_idx = lv_op_idx.
          ELSEIF lv_open_has_star = abap_true AND lv_open_star_idx = 0.
            lv_open_star_idx = lv_op_idx.
          ENDIF.
        ENDLOOP.

        DATA(lv_open_pick) = COND i(
          WHEN lv_open_clean_idx > 0 THEN lv_open_clean_idx
          WHEN lv_open_star_idx > 0
               AND ( p_star = abap_true OR lv_has_clean_base = abap_false )
            THEN lv_open_star_idx
          ELSE 0 ).
        IF lv_open_pick > 0.
          ASSIGN lt_insts[ lv_open_pick ] TO FIELD-SYMBOL(<ls_open_i>).
          LOOP AT lt_csv_flds INTO ls_cf_op.
            READ TABLE <ls_open_i>-fields ASSIGNING FIELD-SYMBOL(<ls_tf_op>) WITH KEY field = ls_cf_op-field.
            IF sy-subrc = 0 AND <ls_tf_op>-vals IS INITIAL AND <ls_tf_op>-is_su24 = abap_false.
              <ls_tf_op>-vals    = ls_cf_op-vals.
              <ls_tf_op>-changed = abap_true.
            ENDIF.
          ENDLOOP.
          <ls_open_i>-touched = abap_true.
          lv_filled_open = abap_true.
        ENDIF.

        IF lv_filled_open = abap_false.
          lv_best_match = -999999.
          lv_best_idx   = 1.
          LOOP AT lt_insts INTO DATA(ls_ex_sc).
            DATA(lv_cur_idx) = sy-tabix.
            lv_match_cnt = 0.
            LOOP AT ls_ex_sc-fields INTO DATA(ls_sf_om).
              IF line_exists( lt_csv_flds[ field = ls_sf_om-field ] )
                 OR line_exists( gt_usorg_map[ field = ls_sf_om-field ] ).
                CONTINUE.
              ENDIF.
              " Strongly penalize cloning instances that hold '*' or open values on omitted non-org fields
              IF line_exists( ls_sf_om-vals[ low = '*' high = space ] ).
                lv_match_cnt = lv_match_cnt - 1000.
              ELSEIF ls_sf_om-vals IS INITIAL.
                lv_match_cnt = lv_match_cnt - 500.
              ENDIF.
            ENDLOOP.
            LOOP AT lt_csv_flds INTO DATA(ls_cf_sc).
              READ TABLE ls_ex_sc-fields INTO DATA(ls_sf_sc) WITH KEY field = ls_cf_sc-field.
              IF sy-subrc = 0.
                LOOP AT ls_cf_sc-vals INTO DATA(ls_cv_sc).
                  READ TABLE ls_sf_sc-vals WITH KEY low = ls_cv_sc-low high = ls_cv_sc-high
                    TRANSPORTING NO FIELDS.
                  IF sy-subrc = 0.
                    lv_match_cnt = lv_match_cnt + 1.
                  ENDIF.
                ENDLOOP.
              ENDIF.
            ENDLOOP.
            IF lv_match_cnt > lv_best_match.
              lv_best_match = lv_match_cnt.
              lv_best_idx   = lv_cur_idx.
            ENDIF.
          ENDLOOP.

          READ TABLE lt_insts INTO DATA(ls_base) INDEX lv_best_idx.
          IF sy-subrc = 0.
            ls_cand = ls_base.
            CLEAR ls_cand-auth.
            ls_cand-orig_mod = 'U'.
            ls_cand-orig_neu = 'O'.
            ls_cand-is_new   = abap_true.
            ls_cand-soft_del = abap_false.
            ls_cand-touched  = abap_true.
            CLEAR ls_cand-merged_into.
            LOOP AT ls_cand-fields ASSIGNING FIELD-SYMBOL(<ls_cf_new>).
              CLEAR: <ls_cf_new>-orig_vals, <ls_cf_new>-is_su24, <ls_cf_new>-changed.
              <ls_cf_new>-orig_neu = 'O'.
              READ TABLE lt_csv_flds INTO DATA(ls_cf_rep) WITH KEY field = <ls_cf_new>-field.
              IF sy-subrc = 0.
                <ls_cf_new>-vals    = ls_cf_rep-vals.
                <ls_cf_new>-changed = abap_true.
              ENDIF.
            ENDLOOP.
            APPEND ls_cand TO lt_insts.
          ENDIF.
        ENDIF.
      ENDIF.

    ELSE.
      " Single-field Append: prefer non-SU24 instances; protect open '*' display instances on write ACTVT
      READ TABLE lt_csv_flds INTO DATA(ls_cf1) INDEX 1.
      lv_has_nonsu24 = abap_false.
      LOOP AT lt_insts INTO DATA(ls_chk_a).
        READ TABLE ls_chk_a-fields INTO DATA(ls_sf_a) WITH KEY field = ls_cf1-field.
        IF sy-subrc = 0 AND ls_sf_a-is_su24 = abap_false.
          lv_has_nonsu24 = abap_true.
          EXIT.
        ENDIF.
      ENDLOOP.

      lv_is_elev_act = abap_false.
      IF ls_cf1-field = 'ACTVT'.
        LOOP AT ls_cf1-vals INTO DATA(ls_ev).
          IF ls_ev-high IS NOT INITIAL
             OR ls_ev-low = '01' OR ls_ev-low = '02' OR ls_ev-low = '05'
             OR ls_ev-low = '06' OR ls_ev-low = '07' OR ls_ev-low = '10'
             OR ls_ev-low = '16' OR ls_ev-low = '21' OR ls_ev-low = '22'
             OR ls_ev-low = '23' OR ls_ev-low = '24' OR ls_ev-low = '34'
             OR ls_ev-low = '36' OR ls_ev-low = '43' OR ls_ev-low = '60'
             OR ls_ev-low = '64' OR ls_ev-low = '65' OR ls_ev-low = '70'
             OR ls_ev-low = '78' OR ls_ev-low = '85' OR ls_ev-low = '*'.
            lv_is_elev_act = abap_true.
            EXIT.
          ENDIF.
        ENDLOOP.
      ENDIF.

      DATA(lv_app_done)     = abap_false.
      DATA(lv_star_blocked) = abap_false.
      LOOP AT lt_insts ASSIGNING FIELD-SYMBOL(<ls_inst_ap>).
        READ TABLE <ls_inst_ap>-fields ASSIGNING FIELD-SYMBOL(<ls_tf_ap>)
          WITH KEY field = ls_cf1-field.
        IF sy-subrc <> 0.
          CONTINUE.
        ENDIF.
        IF lv_has_nonsu24 = abap_true AND <ls_tf_ap>-is_su24 = abap_true.
          IF strlen( cv_prot_det ) < 200.
            DATA(lv_prot_ap) = |{ iv_object }/{ <ls_inst_ap>-auth }|.
            cv_prot_det = COND #( WHEN cv_prot_det IS INITIAL THEN lv_prot_ap
                                  ELSE |{ cv_prot_det }; { lv_prot_ap }| ).
          ENDIF.
          CONTINUE.
        ENDIF.

        " Check coverage BEFORE *-guard so already-covered instances are not mislabeled as blocked
        PERFORM field_vals_covers USING <ls_tf_ap>-vals ls_cf1-vals CHANGING lv_cov.
        IF lv_cov = abap_true.
          lv_app_done = abap_true.
          IF lv_obj_cov_n IS INITIAL.
            lv_obj_cov_n = |{ iv_object } by { <ls_inst_ap>-auth }|.
          ENDIF.
          CONTINUE.
        ENDIF.

        " Protect maintained instances holding '*' or open on other non-org fields from elevated ACTVT;
        " if ACTVT itself is open under p_star = 'X', allow filling it (strictly safer than p_star -> '*')
        IF lv_is_elev_act = abap_true
           AND NOT ( <ls_tf_ap>-vals IS INITIAL AND p_star = abap_true ).
          lv_has_star = abap_false.
          LOOP AT <ls_inst_ap>-fields INTO DATA(ls_os2) WHERE field <> 'ACTVT'.
            IF line_exists( gt_usorg_map[ field = ls_os2-field ] ).
              CONTINUE.
            ENDIF.
            IF line_exists( ls_os2-vals[ low = '*' high = space ] ) OR ls_os2-vals IS INITIAL.
              lv_has_star = abap_true.
              EXIT.
            ENDIF.
          ENDLOOP.
          IF lv_has_star = abap_true.
            lv_star_blocked = abap_true.
            IF strlen( cv_prot_det ) < 200.
              DATA(lv_prot_st) = |{ iv_object }/{ <ls_inst_ap>-auth }(*-guard)|.
              cv_prot_det = COND #( WHEN cv_prot_det IS INITIAL THEN lv_prot_st
                                    ELSE |{ cv_prot_det }; { lv_prot_st }| ).
            ENDIF.
            CONTINUE.
          ENDIF.
        ENDIF.

        LOOP AT ls_cf1-vals INTO DATA(ls_av).
          APPEND ls_av TO <ls_tf_ap>-vals.
        ENDLOOP.
        PERFORM simplify_field_vals CHANGING <ls_tf_ap>-vals.
        <ls_tf_ap>-changed    = abap_true.
        <ls_inst_ap>-touched  = abap_true.
        lv_app_done           = abap_true.
      ENDLOOP.
      IF lv_app_done = abap_false AND lv_star_blocked = abap_true.
        cv_skip_cnt = cv_skip_cnt + 1.
        IF cv_skip_det IS INITIAL.
          cv_skip_det = |{ iv_object }-{ ls_cf1-field }(*-guard)|.
        ELSEIF strlen( cv_skip_det ) < 150.
          cv_skip_det = |{ cv_skip_det }, { iv_object }-{ ls_cf1-field }(*-guard)|.
        ENDIF.
      ENDIF.
    ENDIF.
  ENDIF.

  " 3. Run lossless consolidation ONLY if CSV actually touched/added at least one instance
  DATA(lv_any_touched) = abap_false.
  LOOP AT lt_insts TRANSPORTING NO FIELDS WHERE touched = abap_true OR is_new = abap_true.
    lv_any_touched = abap_true.
    EXIT.
  ENDLOOP.
  IF lv_any_touched = abap_true.
    PERFORM consolidate_object_instances USING iv_object CHANGING lt_insts.
  ENDIF.

  " 4. Verify SAP authority before applying any net change to ct_pt1250 / ct_pt1251
  PERFORM verify_auto_group_auth USING    iv_object lt_insts
                                 CHANGING cv_abort cv_msg.
  IF cv_abort = abap_true.
    RETURN.
  ENDIF.

  " 5. Commit net changes into ct_pt1250 / ct_pt1251 & report statistics
  PERFORM apply_auto_group_changes USING    iv_object lt_insts lt_csv_flds lv_obj_cov_n
                                   CHANGING ct_pt1250 ct_pt1251 cv_mod1250
                                            cv_upd_cnt cv_upd_det
                                            cv_cons_cnt cv_cons_det
                                            cv_inst_det cv_cov_det
                                            cv_abort cv_msg.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form check_obj_val_auth
*&---------------------------------------------------------------------*
FORM check_obj_val_auth USING    pv_object TYPE xuobject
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

  IF pv_object = 'S_TCODE' AND pv_field = 'TCD'.
    AUTHORITY-CHECK OBJECT 'S_USER_TCD'
      ID 'TCD' DUMMY.
    IF sy-subrc <> 0.
      cv_abort = abap_true.
      cv_msg   = |No authorization (S_USER_TCD) for { pv_object }-{ pv_field }.|.
      RETURN.
    ENDIF.
    IF ( pv_high IS NOT INITIAL AND lv_hi <> lv_lo ) OR lv_lo = '*'
       OR ( lv_lo CA '*+' AND sy-fdpos = 0 ).
      AUTHORITY-CHECK OBJECT 'S_USER_TCD'
        ID 'TCD' FIELD '*'.
      IF sy-subrc <> 0.
        cv_abort = abap_true.
        cv_msg   = |No authorization (S_USER_TCD '*') for { pv_object }-{ pv_field } = '{ pv_low }'.|.
        RETURN.
      ENDIF.
    ELSE.
      AUTHORITY-CHECK OBJECT 'S_USER_TCD'
        ID 'TCD' FIELD lv_lo.
      IF sy-subrc <> 0.
        cv_abort = abap_true.
        cv_msg   = |No authorization (S_USER_TCD) for { pv_object }-{ pv_field } = '{ pv_low }'.|.
        RETURN.
      ENDIF.
      IF lv_lo CA '*+' AND sy-fdpos > 0.
        DATA: lv_tcd_min TYPE xuval,
              lv_tcd_max TYPE xuval.
        IF lv_lo CS '*'.
          DATA(lv_tcd_pos) = sy-fdpos.
          IF lv_tcd_pos >= 20.
            lv_tcd_min = '*'.
            lv_tcd_max = '*'.
          ELSE.
            DATA(lv_tcd_p1) = substring( val = lv_lo off = 0 len = lv_tcd_pos ).
            DATA(lv_tcd_p2) = lv_tcd_p1.
            REPLACE ALL OCCURRENCES OF '+' IN lv_tcd_p1 WITH '!'.
            REPLACE ALL OCCURRENCES OF '+' IN lv_tcd_p2 WITH '~'.
            lv_tcd_min = |{ lv_tcd_p1 }!|.
            lv_tcd_max = |{ lv_tcd_p2 }{ repeat( val = '~' occ = 20 - lv_tcd_pos ) }|.
          ENDIF.
        ELSE.
          DATA(lv_tcd_s1) = CONV string( lv_lo ).
          DATA(lv_tcd_s2) = CONV string( lv_lo ).
          REPLACE ALL OCCURRENCES OF '+' IN lv_tcd_s1 WITH '!'.
          REPLACE ALL OCCURRENCES OF '+' IN lv_tcd_s2 WITH '~'.
          lv_tcd_min = lv_tcd_s1.
          lv_tcd_max = lv_tcd_s2.
        ENDIF.
        AUTHORITY-CHECK OBJECT 'S_USER_TCD'
          ID 'TCD' FIELD lv_tcd_min.
        IF sy-subrc = 0.
          AUTHORITY-CHECK OBJECT 'S_USER_TCD'
            ID 'TCD' FIELD lv_tcd_max.
        ENDIF.
        IF sy-subrc <> 0.
          cv_abort = abap_true.
          cv_msg   = |No authorization (S_USER_TCD wildcard range) for { pv_object }-{ pv_field } = '{ pv_low }'.|.
          RETURN.
        ENDIF.
      ENDIF.
    ENDIF.
  ELSE.
    AUTHORITY-CHECK OBJECT 'S_USER_VAL'
      ID 'OBJECT'     FIELD pv_object
      ID 'AUTH_FIELD' FIELD pv_field
      ID 'AUTH_VALUE' DUMMY.
    IF sy-subrc <> 0.
      cv_abort = abap_true.
      cv_msg   = |No authorization (S_USER_VAL) for { pv_object }-{ pv_field }.|.
      RETURN.
    ENDIF.
    IF ( pv_high IS NOT INITIAL AND lv_hi <> lv_lo )
       OR ( lv_lo CA '*+' AND sy-fdpos = 0 ).
      AUTHORITY-CHECK OBJECT 'S_USER_VAL'
        ID 'OBJECT'     FIELD pv_object
        ID 'AUTH_FIELD' FIELD pv_field
        ID 'AUTH_VALUE' FIELD '*'.
      IF sy-subrc <> 0.
        cv_abort = abap_true.
        cv_msg   = |No authorization (S_USER_VAL '*') for { pv_object }-{ pv_field } [{ pv_low }-{ pv_high }].|.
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
      IF lv_lo CA '*+' AND sy-fdpos > 0.
        DATA: lv_val_min TYPE xuval,
              lv_val_max TYPE xuval.
        IF lv_lo CS '*'.
          DATA(lv_val_pos) = sy-fdpos.
          IF lv_val_pos >= 40.
            lv_val_min = '*'.
            lv_val_max = '*'.
          ELSE.
            DATA(lv_val_p1) = substring( val = lv_lo off = 0 len = lv_val_pos ).
            DATA(lv_val_p2) = lv_val_p1.
            REPLACE ALL OCCURRENCES OF '+' IN lv_val_p1 WITH '!'.
            REPLACE ALL OCCURRENCES OF '+' IN lv_val_p2 WITH '~'.
            lv_val_min = |{ lv_val_p1 }!|.
            lv_val_max = |{ lv_val_p2 }{ repeat( val = '~' occ = 40 - lv_val_pos ) }|.
          ENDIF.
        ELSE.
          DATA(lv_val_s1) = CONV string( lv_lo ).
          DATA(lv_val_s2) = CONV string( lv_lo ).
          REPLACE ALL OCCURRENCES OF '+' IN lv_val_s1 WITH '!'.
          REPLACE ALL OCCURRENCES OF '+' IN lv_val_s2 WITH '~'.
          lv_val_min = lv_val_s1.
          lv_val_max = lv_val_s2.
        ENDIF.
        AUTHORITY-CHECK OBJECT 'S_USER_VAL'
          ID 'OBJECT'     FIELD pv_object
          ID 'AUTH_FIELD' FIELD pv_field
          ID 'AUTH_VALUE' FIELD lv_val_min.
        IF sy-subrc = 0.
          AUTHORITY-CHECK OBJECT 'S_USER_VAL'
            ID 'OBJECT'     FIELD pv_object
            ID 'AUTH_FIELD' FIELD pv_field
            ID 'AUTH_VALUE' FIELD lv_val_max.
        ENDIF.
        IF sy-subrc <> 0.
          cv_abort = abap_true.
          cv_msg   = |No authorization (S_USER_VAL wildcard range) for { pv_object }-{ pv_field } = '{ pv_low }'.|.
          RETURN.
        ENDIF.
      ENDIF.
    ENDIF.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form check_s_start_auth
*&---------------------------------------------------------------------*
FORM check_s_start_auth USING    pv_field  TYPE xufield
                                 pv_auth   TYPE xuauth
                                 pt_1251   TYPE ty_t_pt1251
                                 pt_target TYPE ty_t_role_auth
                        CHANGING cv_abort  TYPE abap_bool
                                 cv_msg    TYPE string.
  DATA: lt_old_pgm TYPE STANDARD TABLE OF xuval,
        lt_old_typ TYPE STANDARD TABLE OF xuval,
        lt_old_nam TYPE STANDARD TABLE OF xuval,
        lt_new_pgm TYPE STANDARD TABLE OF xuval,
        lt_new_typ TYPE STANDARD TABLE OF xuval,
        lt_new_nam TYPE STANDARD TABLE OF xuval,
        lt_add_cur TYPE STANDARD TABLE OF xuval,
        lt_rem_cur TYPE STANDARD TABLE OF xuval,
        lt_chk_p   TYPE STANDARD TABLE OF xuval,
        lt_chk_t   TYPE STANDARD TABLE OF xuval,
        lt_chk_n   TYPE STANDARD TABLE OF xuval,
        lv_lo      TYPE xuval,
        lv_hi      TYPE xuval,
        lv_chk     TYPE xuval,
        lv_sta_rc  TYPE sysubrc.

  CLEAR: cv_abort, cv_msg.

  AUTHORITY-CHECK OBJECT 'S_USER_STA'
    ID 'AUTHPGMID'  DUMMY
    ID 'AUTHOBJTYP' DUMMY
    ID 'AUTHOBJNAM' DUMMY.
  IF sy-subrc <> 0.
    cv_abort = abap_true.
    cv_msg   = 'No authorization (S_USER_STA) for S_START.'.
    RETURN.
  ENDIF.

  DATA: lt_old_raw TYPE ty_t_val_pair,
        lt_new_raw TYPE ty_t_val_pair.
  CLEAR: lt_old_raw, lt_new_raw.

  LOOP AT pt_1251 INTO DATA(ls_p)
    WHERE object = 'S_START' AND auth = pv_auth
      AND deleted = space AND copied <> 'I'.
    IF ( ls_p-low IS INITIAL OR ls_p-low = '-1' OR ls_p-low = '$' OR ls_p-low = ''' ''' OR ls_p-low = '''''' )
       AND ls_p-high IS INITIAL.
      CONTINUE.
    ENDIF.
    lv_lo  = COND xuval( WHEN ls_p-low = ''' ''' OR ls_p-low = '''''' THEN space ELSE ls_p-low ).
    lv_hi  = COND xuval( WHEN ls_p-high = ''' ''' OR ls_p-high = '''''' THEN space ELSE ls_p-high ).
    IF ls_p-field = pv_field.
      APPEND VALUE ty_val_pair( low = lv_lo high = lv_hi ) TO lt_old_raw.
    ENDIF.
    lv_chk = COND xuval( WHEN ls_p-high IS NOT INITIAL AND lv_hi <> lv_lo THEN '*' ELSE lv_lo ).
    IF lv_chk IS INITIAL.
      CONTINUE.
    ENDIF.
    CASE ls_p-field.
      WHEN 'AUTHPGMID'.  APPEND lv_chk TO lt_old_pgm.
      WHEN 'AUTHOBJTYP'. APPEND lv_chk TO lt_old_typ.
      WHEN 'AUTHOBJNAM'. APPEND lv_chk TO lt_old_nam.
    ENDCASE.
  ENDLOOP.

  SORT: lt_old_pgm, lt_old_typ, lt_old_nam, lt_old_raw.
  DELETE ADJACENT DUPLICATES FROM: lt_old_pgm, lt_old_typ, lt_old_nam, lt_old_raw.

  lt_new_pgm = lt_old_pgm.
  lt_new_typ = lt_old_typ.
  lt_new_nam = lt_old_nam.
  CASE pv_field.
    WHEN 'AUTHPGMID'.  CLEAR lt_new_pgm.
    WHEN 'AUTHOBJTYP'. CLEAR lt_new_typ.
    WHEN 'AUTHOBJNAM'. CLEAR lt_new_nam.
  ENDCASE.
  LOOP AT pt_target INTO DATA(ls_t).
    IF ( ls_t-val_low IS INITIAL OR ls_t-val_low = '-1' OR ls_t-val_low = '$'
         OR ls_t-val_low = ''' ''' OR ls_t-val_low = '''''' )
       AND ls_t-val_high IS INITIAL.
      CONTINUE.
    ENDIF.
    lv_lo  = COND xuval( WHEN ls_t-val_low = ''' ''' OR ls_t-val_low = '''''' THEN space ELSE ls_t-val_low ).
    lv_hi  = COND xuval( WHEN ls_t-val_high = ''' ''' OR ls_t-val_high = '''''' THEN space ELSE ls_t-val_high ).
    APPEND VALUE ty_val_pair( low = lv_lo high = lv_hi ) TO lt_new_raw.
    lv_chk = COND xuval( WHEN ls_t-val_high IS NOT INITIAL AND lv_hi <> lv_lo THEN '*' ELSE lv_lo ).
    IF lv_chk IS INITIAL.
      CONTINUE.
    ENDIF.
    CASE pv_field.
      WHEN 'AUTHPGMID'.  APPEND lv_chk TO lt_new_pgm.
      WHEN 'AUTHOBJTYP'. APPEND lv_chk TO lt_new_typ.
      WHEN 'AUTHOBJNAM'. APPEND lv_chk TO lt_new_nam.
    ENDCASE.
  ENDLOOP.

  SORT: lt_new_pgm, lt_new_typ, lt_new_nam, lt_new_raw.
  DELETE ADJACENT DUPLICATES FROM: lt_new_pgm, lt_new_typ, lt_new_nam, lt_new_raw.

  " Compute raw (low, high) diffs BEFORE normalizing ranges -> '*' so replacing a range with '*' is checked
  LOOP AT lt_new_raw INTO DATA(ls_nr).
    READ TABLE lt_old_raw WITH KEY low = ls_nr-low high = ls_nr-high TRANSPORTING NO FIELDS.
    IF sy-subrc <> 0.
      lv_chk = COND xuval( WHEN ls_nr-high IS NOT INITIAL AND ls_nr-high <> ls_nr-low THEN '*' ELSE ls_nr-low ).
      IF lv_chk IS NOT INITIAL.
        APPEND lv_chk TO lt_add_cur.
      ENDIF.
    ENDIF.
  ENDLOOP.
  LOOP AT lt_old_raw INTO DATA(ls_or).
    READ TABLE lt_new_raw WITH KEY low = ls_or-low high = ls_or-high TRANSPORTING NO FIELDS.
    IF sy-subrc <> 0.
      lv_chk = COND xuval( WHEN ls_or-high IS NOT INITIAL AND ls_or-high <> ls_or-low THEN '*' ELSE ls_or-low ).
      IF lv_chk IS NOT INITIAL.
        APPEND lv_chk TO lt_rem_cur.
      ENDIF.
    ENDIF.
  ENDLOOP.
  SORT: lt_add_cur, lt_rem_cur.
  DELETE ADJACENT DUPLICATES FROM: lt_add_cur, lt_rem_cur.

  IF lt_add_cur IS NOT INITIAL.
    lt_chk_p = lt_new_pgm.
    lt_chk_t = lt_new_typ.
    lt_chk_n = lt_new_nam.
    CASE pv_field.
      WHEN 'AUTHPGMID'.  lt_chk_p = lt_add_cur.
      WHEN 'AUTHOBJTYP'. lt_chk_t = lt_add_cur.
      WHEN 'AUTHOBJNAM'. lt_chk_n = lt_add_cur.
    ENDCASE.
    IF lt_chk_p IS INITIAL. APPEND space TO lt_chk_p. ENDIF.
    IF lt_chk_t IS INITIAL. APPEND space TO lt_chk_t. ENDIF.
    IF lt_chk_n IS INITIAL. APPEND space TO lt_chk_n. ENDIF.

    LOOP AT lt_chk_p INTO DATA(lv_p).
      LOOP AT lt_chk_t INTO DATA(lv_t).
        LOOP AT lt_chk_n INTO DATA(lv_n).
          PERFORM exec_s_user_sta_check USING lv_p lv_t lv_n CHANGING lv_sta_rc.
          IF lv_sta_rc <> 0.
            cv_abort = abap_true.
            cv_msg   = |No authorization (S_USER_STA) for S_START [{ lv_p }/{ lv_t }/{ lv_n }].|.
            RETURN.
          ENDIF.
        ENDLOOP.
      ENDLOOP.
    ENDLOOP.
  ENDIF.

  IF lt_rem_cur IS NOT INITIAL.
    lt_chk_p = lt_old_pgm.
    lt_chk_t = lt_old_typ.
    lt_chk_n = lt_old_nam.
    CASE pv_field.
      WHEN 'AUTHPGMID'.  lt_chk_p = lt_rem_cur.
      WHEN 'AUTHOBJTYP'. lt_chk_t = lt_rem_cur.
      WHEN 'AUTHOBJNAM'. lt_chk_n = lt_rem_cur.
    ENDCASE.
    IF lt_chk_p IS INITIAL. APPEND space TO lt_chk_p. ENDIF.
    IF lt_chk_t IS INITIAL. APPEND space TO lt_chk_t. ENDIF.
    IF lt_chk_n IS INITIAL. APPEND space TO lt_chk_n. ENDIF.

    LOOP AT lt_chk_p INTO lv_p.
      LOOP AT lt_chk_t INTO lv_t.
        LOOP AT lt_chk_n INTO lv_n.
          PERFORM exec_s_user_sta_check USING lv_p lv_t lv_n CHANGING lv_sta_rc.
          IF lv_sta_rc <> 0.
            cv_abort = abap_true.
            cv_msg   = |No authorization (S_USER_STA) to replace S_START [{ lv_p }/{ lv_t }/{ lv_n }].|.
            RETURN.
          ENDIF.
        ENDLOOP.
      ENDLOOP.
    ENDLOOP.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form exec_s_user_sta_check
*&---------------------------------------------------------------------*
FORM exec_s_user_sta_check USING    iv_p     TYPE xuval
                                    iv_t     TYPE xuval
                                    iv_n     TYPE xuval
                           CHANGING ev_subrc TYPE sysubrc.
  DATA: lv_p_eff TYPE xuval,
        lv_t_eff TYPE xuval,
        lv_n_eff TYPE xuval,
        lv_p_min TYPE xuval,
        lv_p_max TYPE xuval,
        lv_t_min TYPE xuval,
        lv_t_max TYPE xuval,
        lv_n_min TYPE xuval,
        lv_n_max TYPE xuval,
        lv_w_chk TYPE abap_bool.

  IF strlen( condense( CONV string( iv_p ) ) ) > 4 OR strlen( condense( CONV string( iv_t ) ) ) > 4.
    ev_subrc = 12.
    RETURN.
  ENDIF.

  " Guard wildcard bypasses on S_USER_STA (leading * / + -> '*', partial * / + -> min/max probes)
  lv_p_eff = iv_p. lv_p_min = iv_p. lv_p_max = iv_p.
  lv_t_eff = iv_t. lv_t_min = iv_t. lv_t_max = iv_t.
  lv_n_eff = iv_n. lv_n_min = iv_n. lv_n_max = iv_n.

  IF lv_p_eff CA '*+'.
    IF sy-fdpos = 0.
      lv_p_eff = '*'. lv_p_min = '*'. lv_p_max = '*'.
    ELSE.
      lv_w_chk = abap_true.
      IF lv_p_eff CS '*'.
        DATA(lv_p_pos) = sy-fdpos.
        IF lv_p_pos >= 4.
          lv_p_min = '*'. lv_p_max = '*'.
        ELSE.
          DATA(lv_pp1) = substring( val = lv_p_eff off = 0 len = lv_p_pos ).
          DATA(lv_pp2) = lv_pp1.
          REPLACE ALL OCCURRENCES OF '+' IN lv_pp1 WITH '!'.
          REPLACE ALL OCCURRENCES OF '+' IN lv_pp2 WITH '~'.
          lv_p_min = |{ lv_pp1 }!|.
          lv_p_max = |{ lv_pp2 }{ repeat( val = '~' occ = 4 - lv_p_pos ) }|.
        ENDIF.
      ELSE.
        DATA(lv_ps1) = CONV string( lv_p_eff ). DATA(lv_ps2) = CONV string( lv_p_eff ).
        REPLACE ALL OCCURRENCES OF '+' IN lv_ps1 WITH '!'.
        REPLACE ALL OCCURRENCES OF '+' IN lv_ps2 WITH '~'.
        lv_p_min = lv_ps1. lv_p_max = lv_ps2.
      ENDIF.
    ENDIF.
  ENDIF.

  IF lv_t_eff CA '*+'.
    IF sy-fdpos = 0.
      lv_t_eff = '*'. lv_t_min = '*'. lv_t_max = '*'.
    ELSE.
      lv_w_chk = abap_true.
      IF lv_t_eff CS '*'.
        DATA(lv_t_pos) = sy-fdpos.
        IF lv_t_pos >= 4.
          lv_t_min = '*'. lv_t_max = '*'.
        ELSE.
          DATA(lv_tp1) = substring( val = lv_t_eff off = 0 len = lv_t_pos ).
          DATA(lv_tp2) = lv_tp1.
          REPLACE ALL OCCURRENCES OF '+' IN lv_tp1 WITH '!'.
          REPLACE ALL OCCURRENCES OF '+' IN lv_tp2 WITH '~'.
          lv_t_min = |{ lv_tp1 }!|.
          lv_t_max = |{ lv_tp2 }{ repeat( val = '~' occ = 4 - lv_t_pos ) }|.
        ENDIF.
      ELSE.
        DATA(lv_ts1) = CONV string( lv_t_eff ). DATA(lv_ts2) = CONV string( lv_t_eff ).
        REPLACE ALL OCCURRENCES OF '+' IN lv_ts1 WITH '!'.
        REPLACE ALL OCCURRENCES OF '+' IN lv_ts2 WITH '~'.
        lv_t_min = lv_ts1. lv_t_max = lv_ts2.
      ENDIF.
    ENDIF.
  ENDIF.

  IF lv_n_eff CA '*+'.
    IF sy-fdpos = 0.
      lv_n_eff = '*'. lv_n_min = '*'. lv_n_max = '*'.
    ELSE.
      lv_w_chk = abap_true.
      IF lv_n_eff CS '*'.
        DATA(lv_n_pos) = sy-fdpos.
        IF lv_n_pos >= 40.
          lv_n_min = '*'. lv_n_max = '*'.
        ELSE.
          DATA(lv_np1) = substring( val = lv_n_eff off = 0 len = lv_n_pos ).
          DATA(lv_np2) = lv_np1.
          REPLACE ALL OCCURRENCES OF '+' IN lv_np1 WITH '!'.
          REPLACE ALL OCCURRENCES OF '+' IN lv_np2 WITH '~'.
          lv_n_min = |{ lv_np1 }!|.
          lv_n_max = |{ lv_np2 }{ repeat( val = '~' occ = 40 - lv_n_pos ) }|.
        ENDIF.
      ELSE.
        DATA(lv_ns1) = CONV string( lv_n_eff ). DATA(lv_ns2) = CONV string( lv_n_eff ).
        REPLACE ALL OCCURRENCES OF '+' IN lv_ns1 WITH '!'.
        REPLACE ALL OCCURRENCES OF '+' IN lv_ns2 WITH '~'.
        lv_n_min = lv_ns1. lv_n_max = lv_ns2.
      ENDIF.
    ENDIF.
  ENDIF.

  PERFORM exec_s_user_sta_raw USING lv_p_eff lv_t_eff lv_n_eff CHANGING ev_subrc.
  IF ev_subrc = 0 AND lv_w_chk = abap_true.
    PERFORM exec_s_user_sta_raw USING lv_p_min lv_t_min lv_n_min CHANGING ev_subrc.
    IF ev_subrc = 0.
      PERFORM exec_s_user_sta_raw USING lv_p_max lv_t_max lv_n_max CHANGING ev_subrc.
    ENDIF.
  ENDIF.
ENDFORM.

FORM exec_s_user_sta_raw USING    iv_p     TYPE xuval
                                  iv_t     TYPE xuval
                                  iv_n     TYPE xuval
                         CHANGING ev_subrc TYPE sysubrc.
  DATA: lv_p4  TYPE authpgmid,
        lv_t4  TYPE authobjtyp,
        lv_n40 TYPE authobjnam.

  lv_p4  = iv_p.
  lv_t4  = iv_t.
  lv_n40 = iv_n.

  IF lv_p4 IS INITIAL AND lv_t4 IS INITIAL AND lv_n40 IS INITIAL.
    AUTHORITY-CHECK OBJECT 'S_USER_STA'
      ID 'AUTHPGMID'  DUMMY
      ID 'AUTHOBJTYP' DUMMY
      ID 'AUTHOBJNAM' DUMMY.
  ELSEIF lv_p4 IS NOT INITIAL AND lv_t4 IS INITIAL AND lv_n40 IS INITIAL.
    AUTHORITY-CHECK OBJECT 'S_USER_STA'
      ID 'AUTHPGMID'  FIELD lv_p4
      ID 'AUTHOBJTYP' DUMMY
      ID 'AUTHOBJNAM' DUMMY.
  ELSEIF lv_p4 IS INITIAL AND lv_t4 IS NOT INITIAL AND lv_n40 IS INITIAL.
    AUTHORITY-CHECK OBJECT 'S_USER_STA'
      ID 'AUTHPGMID'  DUMMY
      ID 'AUTHOBJTYP' FIELD lv_t4
      ID 'AUTHOBJNAM' DUMMY.
  ELSEIF lv_p4 IS INITIAL AND lv_t4 IS INITIAL AND lv_n40 IS NOT INITIAL.
    AUTHORITY-CHECK OBJECT 'S_USER_STA'
      ID 'AUTHPGMID'  DUMMY
      ID 'AUTHOBJTYP' DUMMY
      ID 'AUTHOBJNAM' FIELD lv_n40.
  ELSEIF lv_p4 IS NOT INITIAL AND lv_t4 IS NOT INITIAL AND lv_n40 IS INITIAL.
    AUTHORITY-CHECK OBJECT 'S_USER_STA'
      ID 'AUTHPGMID'  FIELD lv_p4
      ID 'AUTHOBJTYP' FIELD lv_t4
      ID 'AUTHOBJNAM' DUMMY.
  ELSEIF lv_p4 IS NOT INITIAL AND lv_t4 IS INITIAL AND lv_n40 IS NOT INITIAL.
    AUTHORITY-CHECK OBJECT 'S_USER_STA'
      ID 'AUTHPGMID'  FIELD lv_p4
      ID 'AUTHOBJTYP' DUMMY
      ID 'AUTHOBJNAM' FIELD lv_n40.
  ELSEIF lv_p4 IS INITIAL AND lv_t4 IS NOT INITIAL AND lv_n40 IS NOT INITIAL.
    AUTHORITY-CHECK OBJECT 'S_USER_STA'
      ID 'AUTHPGMID'  DUMMY
      ID 'AUTHOBJTYP' FIELD lv_t4
      ID 'AUTHOBJNAM' FIELD lv_n40.
  ELSE.
    AUTHORITY-CHECK OBJECT 'S_USER_STA'
      ID 'AUTHPGMID'  FIELD lv_p4
      ID 'AUTHOBJTYP' FIELD lv_t4
      ID 'AUTHOBJNAM' FIELD lv_n40.
  ENDIF.
  ev_subrc = sy-subrc.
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
* 6. ALV EVENT HANDLER DEFINITION & IMPLEMENTATION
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
      lo_display->set_list_header( 'Batch Authorization Objects Update Execution Results' ).

      " Format Columns
      lo_cols = lo_alv->get_columns( ).
      lo_cols->set_optimize( abap_true ).

      " Format Column: STATUS
      lo_col ?= lo_cols->get_column( 'STATUS' ).
      lo_col->set_short_text( 'Status' ).
      lo_col->set_medium_text( 'Status' ).
      lo_col->set_long_text( 'Status' ).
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

      " Format Column: AUTH_FILE_CNT
      lo_col ?= lo_cols->get_column( 'AUTH_FILE_CNT' ).
      lo_col->set_short_text( 'File Items' ).
      lo_col->set_medium_text( 'File Items Cnt' ).
      lo_col->set_long_text( 'Object-Fields in Input File' ).
      lo_col->set_alignment( if_salv_c_alignment=>right ).

      " Format Column: AUTH_UPD_CNT
      lo_col ?= lo_cols->get_column( 'AUTH_UPD_CNT' ).
      lo_col->set_short_text( 'Upd Fields' ).
      lo_col->set_medium_text( 'Updated Fields' ).
      lo_col->set_long_text( 'Fields Updated in Role' ).
      lo_col->set_alignment( if_salv_c_alignment=>right ).

      " Format Column: AUTH_SKIP_CNT
      lo_col ?= lo_cols->get_column( 'AUTH_SKIP_CNT' ).
      lo_col->set_short_text( 'Skip Items' ).
      lo_col->set_medium_text( 'Skipped Items' ).
      lo_col->set_long_text( 'Skipped (Not in Role)' ).
      lo_col->set_alignment( if_salv_c_alignment=>right ).

      " Format Column: AUTH_UPD_DET
      lo_col ?= lo_cols->get_column( 'AUTH_UPD_DET' ).
      lo_col->set_short_text( 'Upd Det' ).
      lo_col->set_medium_text( 'Updated Details' ).
      lo_col->set_long_text( 'Summary of Updated Object-Fields' ).

      " Format Column: AUTH_SKIP_DET
      lo_col ?= lo_cols->get_column( 'AUTH_SKIP_DET' ).
      lo_col->set_short_text( 'Skip Det' ).
      lo_col->set_medium_text( 'Skipped Details' ).
      lo_col->set_long_text( 'Summary of Skipped Object-Fields' ).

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

  DATA: lt_50    TYPE ty_t_pt1250,
        lt_51    TYPE ty_t_pt1251,
        lt_c51   TYPE ty_t_pt1251,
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
