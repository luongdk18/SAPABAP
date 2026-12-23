*&---------------------------------------------------------------------*
*& Report Z_ROLE_01_CREATE_MASTER
*&---------------------------------------------------------------------*
*& Purpose: Batch Role Creation & Menu Structuring from CSV
*& Description:
*&   Uploads role definitions containing Role Name, Role Description,
*&   and Transaction Codes (TCodes). Groups multiple TCodes into single
*&   roles, creates a dedicated Menu Folder named after the Role
*&   Description, nests all assigned TCodes under this folder, and
*&   automatically generates the authorization profiles.
*&
*& File format (CSV .csv):
*&   Col 1: Role Name        (e.g., Z_FI_GL_ACCOUNTING)
*&   Col 2: Role Description (e.g., General Ledger Accounting Role)
*&   Col 3: TCode            (e.g., FB01, FS00, or N/A)
*&
*& Author: Antigravity AI (SAP Basis Engineering)
*& Package: $TMP (Local Object) or Custom Package
*&---------------------------------------------------------------------*
REPORT z_role_01_create_master.

*----------------------------------------------------------------------*
* 1. TYPES & DATA DEFINITIONS
*----------------------------------------------------------------------*
TYPES: BEGIN OF ty_raw_row,
         col1 TYPE string,
         col2 TYPE string,
         col3 TYPE string,
       END OF ty_raw_row.

TYPES: BEGIN OF ty_role_entry,
         agr_name  TYPE agr_name,
         role_desc TYPE agr_title,
         tcode_cnt TYPE i,
       END OF ty_role_entry.

TYPES: BEGIN OF ty_tcode_entry,
         agr_name TYPE agr_name,
         tcode    TYPE tcode,
         ttext    TYPE ttext_stct,
         is_valid TYPE abap_bool,
       END OF ty_tcode_entry.

TYPES: BEGIN OF ty_alv_result,
         status         TYPE char12,         " Status Icon & Code: @08@ [OK], @09@ [WARN], @0A@ [ERR]
         action         TYPE char12,         " Action: Created / Updated / Up-To-Date / Simulated / Skipped / Error
         agr_name       TYPE agr_name,       " Role ID (Hotspot to PFCG)
         role_desc      TYPE agr_title,      " Role Description
         folder_name    TYPE agr_title,      " Menu Folder Name (= Role Description)
         tcode_cnt      TYPE i,              " Count of TCodes in File
         tcodes         TYPE string,         " Comma-separated list of TCodes in File
         tcodes_add     TYPE string,         " TCodes Added (Synchronized)
         tcodes_del     TYPE string,         " TCodes Removed (Synchronized)
         invalid_tcodes TYPE string,         " Invalid TCodes (Not found in TSTC)
         derived_roles  TYPE string,         " Child Derived Roles Adjusted
         profile        TYPE xuprofile,      " Generated Profile Name
         message        TYPE string,         " Execution Status / BAPI Message
       END OF ty_alv_result.

TYPES: ty_t_agr_1252   TYPE STANDARD TABLE OF agr_1252   WITH DEFAULT KEY,
       ty_t_agr_shier  TYPE STANDARD TABLE OF agr_shier  WITH DEFAULT KEY,
       ty_t_agr_shiert TYPE STANDARD TABLE OF agr_shiert WITH DEFAULT KEY,
       ty_t_pt1250     TYPE STANDARD TABLE OF pt1250     WITH DEFAULT KEY,
       ty_t_pt1251     TYPE STANDARD TABLE OF pt1251     WITH DEFAULT KEY.

CONSTANTS: gc_status_ok   TYPE char12 VALUE '@08@ [OK]',
           gc_status_warn TYPE char12 VALUE '@09@ [WARN]',
           gc_status_err  TYPE char12 VALUE '@0A@ [ERR]'.

DATA: gt_raw_rows        TYPE STANDARD TABLE OF ty_raw_row,
      gt_roles           TYPE STANDARD TABLE OF ty_role_entry,
      gt_tcodes          TYPE STANDARD TABLE OF ty_tcode_entry,
      gt_results         TYPE STANDARD TABLE OF ty_alv_result,
      gt_usorg_map       TYPE SORTED TABLE OF usorg
                           WITH NON-UNIQUE KEY field
                           WITH NON-UNIQUE SORTED KEY by_varbl COMPONENTS varbl,
      gt_oversized_roles TYPE STANDARD TABLE OF string.

*----------------------------------------------------------------------*
* 2. SELECTION SCREEN
*----------------------------------------------------------------------*
SELECTION-SCREEN BEGIN OF BLOCK b_file WITH FRAME TITLE b_tit1.
  PARAMETERS: p_file TYPE localfile OBLIGATORY.
SELECTION-SCREEN END OF BLOCK b_file.

SELECTION-SCREEN BEGIN OF BLOCK b_opt WITH FRAME TITLE b_tit2.
  PARAMETERS: p_test   TYPE abap_bool AS CHECKBOX DEFAULT 'X',
              p_upd    TYPE abap_bool AS CHECKBOX DEFAULT 'X',
              p_sync   TYPE abap_bool AS CHECKBOX DEFAULT 'X',
              p_genprf TYPE abap_bool AS CHECKBOX DEFAULT 'X',
              p_orgdef TYPE abap_bool AS CHECKBOX DEFAULT 'X',
              p_star   TYPE abap_bool AS CHECKBOX DEFAULT 'X',
              p_chktc  TYPE abap_bool AS CHECKBOX DEFAULT 'X',
              p_adjder TYPE abap_bool AS CHECKBOX DEFAULT 'X'.
SELECTION-SCREEN END OF BLOCK b_opt.

*----------------------------------------------------------------------*
* 3. INITIALIZATION & SCREEN EVENTS
*----------------------------------------------------------------------*
INITIALIZATION.
  b_tit1 = 'Input CSV File (.csv)'(b01).
  b_tit2 = 'Execution & Authorization Options'(b02).

  %_p_file_%_app_%-text   = 'File Path'.
  %_p_test_%_app_%-text   = 'Simulation (Test Run)'.
  %_p_upd_%_app_%-text    = 'Update Existing Roles'.
  %_p_sync_%_app_%-text   = 'Two-Way Sync (Remove Surplus)'.
  %_p_genprf_%_app_%-text = 'Auto-Generate Auth Profiles'.
  %_p_orgdef_%_app_%-text = 'Master Org = -1 (Off = "*")'.
  %_p_star_%_app_%-text   = 'Fill All Open Auths with "*"'.
  %_p_chktc_%_app_%-text  = 'Validate TCodes in TSTC'.
  %_p_adjder_%_app_%-text = 'Adjust Child Derived Roles'.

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
  CLEAR gt_usorg_map.
  SELECT * FROM usorg INTO TABLE @gt_usorg_map.
  PERFORM upload_and_parse_file.
  PERFORM process_role_generation.
  PERFORM display_alv_results.

*&---------------------------------------------------------------------*
*& Form f4_file_open
*&---------------------------------------------------------------------*
FORM f4_file_open CHANGING cv_file TYPE localfile.
  DATA: lt_file_table TYPE filetable,
        lv_rc         TYPE i.

  cl_gui_frontend_services=>file_open_dialog(
    EXPORTING
      window_title            = 'Select Master Role CSV File'
      file_filter             = 'Master Role CSV (*01_Master*.csv)|*01_Master*.csv|CSV Files (*.csv)|*.csv|All Files (*.*)|*.*'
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
    MESSAGE |Invalid file '{ lv_fname }'. Expected CSV file (*_01_Master_converted.csv).| TYPE 'E'.
  ENDIF.

  IF NOT ( lv_up CS '01_MASTER' OR lv_up CS '_MASTER' )
     OR lv_up CS '02_DERIVE' OR lv_up CS '03A_ORG' OR lv_up CS '03B_AUTH'
     OR lv_up CS '03B_OBJECT' OR lv_up CS '03C_ACTIVITY' OR lv_up CS '04_COMPOSITE'
     OR lv_up CS '01_CREATE' OR lv_up CS '02_ASSIGN'.
    MESSAGE |Invalid file '{ lv_fname }' for Z_ROLE_01_CREATE_MASTER. Expected '*_01_Master_converted.csv'.| TYPE 'E'.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form check_authority
*&---------------------------------------------------------------------*
FORM check_authority.
  IF p_test = abap_true.
    AUTHORITY-CHECK OBJECT 'S_USER_AGR'
      ID 'ACT_GROUP' DUMMY
      ID 'ACTVT'     FIELD '03'.
    IF sy-subrc <> 0.
      MESSAGE 'Missing authorization to display roles (S_USER_AGR ACTVT 03).' TYPE 'E'.
    ENDIF.
    RETURN.
  ENDIF.

  AUTHORITY-CHECK OBJECT 'S_USER_AGR'
    ID 'ACT_GROUP' DUMMY
    ID 'ACTVT'     FIELD '01'.
  IF sy-subrc <> 0.
    AUTHORITY-CHECK OBJECT 'S_USER_AGR'
      ID 'ACT_GROUP' DUMMY
      ID 'ACTVT'     FIELD '02'.
    IF sy-subrc <> 0.
      MESSAGE 'Missing authorization for role creation/change (S_USER_AGR ACTVT 01/02).' TYPE 'E'.
    ENDIF.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form upload_and_parse_file
*&---------------------------------------------------------------------*
FORM upload_and_parse_file.
  CLEAR: gt_raw_rows, gt_roles, gt_tcodes, gt_results.

  PERFORM read_csv_file USING p_file.

  IF gt_raw_rows IS INITIAL.
    MESSAGE 'No valid data found in the uploaded file.' TYPE 'S' DISPLAY LIKE 'E'.
    STOP.
  ENDIF.

  PERFORM aggregate_and_validate_data.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form read_csv_file
*&---------------------------------------------------------------------*
FORM read_csv_file USING iv_file TYPE localfile.
  DATA: lt_lines    TYPE TABLE OF string,
        lv_filepath TYPE string,
        ls_raw      TYPE ty_raw_row.

  lv_filepath = iv_file.

  cl_gui_frontend_services=>gui_upload(
    EXPORTING
      filename                = lv_filepath
      filetype                = 'ASC'
      codepage                = '4110'
    CHANGING
      data_tab                = lt_lines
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
  DATA: lv_file_delim      TYPE c LENGTH 1 VALUE ',',
        lv_delim_set       TYPE abap_bool VALUE abap_false,
        lv_first_non_empty TYPE abap_bool VALUE abap_false.

  LOOP AT lt_lines INTO DATA(lv_line).
    DATA(lv_tabix) = sy-tabix.
    IF lv_tabix = 1 AND lv_line IS NOT INITIAL AND lv_line(1) = lv_utf8_bom.
      SHIFT lv_line LEFT BY 1 PLACES.
    ENDIF.
    REPLACE ALL OCCURRENCES OF cl_abap_char_utilities=>cr_lf(1) IN lv_line WITH ''.
    IF lv_line IS INITIAL.
      CONTINUE.
    ENDIF.

    IF lv_delim_set = abap_false.
      PERFORM detect_csv_delimiter USING lv_line CHANGING lv_file_delim.
      lv_delim_set = abap_true.
    ENDIF.

    CLEAR ls_raw.
    PERFORM parse_csv_line USING lv_line lv_file_delim
                           CHANGING ls_raw-col1 ls_raw-col2 ls_raw-col3.

    DATA(lv_c1_up) = to_upper( ls_raw-col1 ).
    DATA(lv_c2_up) = to_upper( ls_raw-col2 ).
    DATA(lv_c3_up) = to_upper( ls_raw-col3 ).

    IF lv_first_non_empty = abap_false.
      lv_first_non_empty = abap_true.
      IF lv_c2_up = 'DERIVED ROLE' OR lv_c2_up = 'ORG_LEVEL' OR lv_c2_up = 'OBJECT-FIELD'
         OR lv_c3_up = 'VALUE-LOW' OR lv_c1_up = 'COMPOSITE ROLE' OR lv_c1_up = 'COMPOSITE ROLE NAME'
         OR lv_c3_up = 'SINGLE ROLE' OR lv_c1_up = 'USERNAME'.
        MESSAGE 'Invalid CSV header for Z_ROLE_01_CREATE_MASTER. Expected: Role Name, Role Description, TCode.' TYPE 'E'.
      ENDIF.
      IF lv_c1_up = 'ROLE' OR lv_c1_up = 'ROLE NAME' OR lv_c1_up = 'ROLE_NAME'
         OR lv_c1_up = 'ROLE ID' OR lv_c1_up = 'MASTER ROLE' OR lv_c1_up = 'MASTER_ROLE'.
        CONTINUE.
      ENDIF.
    ENDIF.
    IF lv_c1_up = 'ROLE' OR lv_c1_up = 'ROLE NAME' OR lv_c1_up = 'ROLE_NAME'
       OR lv_c1_up = 'ROLE ID' OR lv_c1_up = 'MASTER ROLE' OR lv_c1_up = 'MASTER_ROLE'.
      CONTINUE.
    ENDIF.

    IF ls_raw-col1 IS NOT INITIAL.
      IF ls_raw-col3 IS INITIAL.
        ls_raw-col3 = 'N/A'.
      ENDIF.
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
                             ev_col3  TYPE string.
  DATA: lt_tokens TYPE STANDARD TABLE OF string,
        lv_len    TYPE i,
        lv_in_q   TYPE abap_bool VALUE abap_false,
        lv_cur    TYPE string,
        lv_char   TYPE string,
        lv_next   TYPE string,
        lv_idx    TYPE i,
        lv_delim  TYPE c LENGTH 1.

  CLEAR: ev_col1, ev_col2, ev_col3.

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
    ev_col2 = lt_tokens[ 2 ]. " Keep exact spacing as in input file (no trim/condense)
  ENDIF.
  IF lines( lt_tokens ) >= 3.
    ev_col3 = lt_tokens[ 3 ].
    ev_col3 = to_upper( condense( ev_col3 ) ).
  ENDIF.
ENDFORM.


*&---------------------------------------------------------------------*
*& Form aggregate_and_validate_data
*&---------------------------------------------------------------------*
FORM aggregate_and_validate_data.
  DATA: ls_role     TYPE ty_role_entry,
        ls_tcode    TYPE ty_tcode_entry,
        lv_agr_raw  TYPE string,
        lv_agr_name TYPE agr_name,
        lv_role_dsc TYPE agr_title,
        lv_tcode    TYPE tcode.

  CLEAR gt_oversized_roles.

  LOOP AT gt_raw_rows INTO DATA(ls_raw).
    lv_agr_raw  = to_upper( condense( ls_raw-col1 ) ).
    lv_role_dsc = ls_raw-col2. " Keep exact spacing as in input file
    DATA(lv_raw_tc) = to_upper( condense( ls_raw-col3 ) ).

    IF lv_agr_raw IS INITIAL.
      CONTINUE.
    ENDIF.

    " Guard against silent >30-char truncation
    IF strlen( lv_agr_raw ) > 30.
      READ TABLE gt_oversized_roles WITH KEY table_line = lv_agr_raw TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        APPEND lv_agr_raw TO gt_oversized_roles.
      ENDIF.
      CONTINUE.
    ENDIF.

    lv_agr_name = lv_agr_raw.

    " Maintain Role Header (preserve blank CSV description so existing role texts are not overwritten)
    READ TABLE gt_roles ASSIGNING FIELD-SYMBOL(<ls_r>)
      WITH KEY agr_name = lv_agr_name.
    IF sy-subrc <> 0.
      CLEAR ls_role.
      ls_role-agr_name  = lv_agr_name.
      ls_role-role_desc = lv_role_dsc.
      ls_role-tcode_cnt = 0.
      APPEND ls_role TO gt_roles.
    ELSE.
      IF <ls_r>-role_desc IS INITIAL AND lv_role_dsc IS NOT INITIAL.
        <ls_r>-role_desc = lv_role_dsc.
      ENDIF.
    ENDIF.

    " Check if role explicitly has no TCodes (N/A)
    IF lv_raw_tc = 'N/A' OR lv_raw_tc = 'NA' OR lv_raw_tc = '-' OR lv_raw_tc = 'NONE' OR lv_raw_tc IS INITIAL.
      CONTINUE.
    ENDIF.

    DATA(lv_tc_too_long) = xsdbool( strlen( lv_raw_tc ) > 20 ).
    lv_tcode = lv_raw_tc.

    " Maintain TCode Assignment (Prevent duplicates per role)
    READ TABLE gt_tcodes WITH KEY agr_name = lv_agr_name tcode = lv_tcode
      TRANSPORTING NO FIELDS.
    IF sy-subrc <> 0.
      CLEAR ls_tcode.
      ls_tcode-agr_name = lv_agr_name.
      ls_tcode-tcode    = lv_tcode.
      ls_tcode-is_valid = xsdbool( lv_tc_too_long = abap_false ).
      APPEND ls_tcode TO gt_tcodes.

      " Increment count
      READ TABLE gt_roles ASSIGNING <ls_r> WITH KEY agr_name = lv_agr_name.
      IF sy-subrc = 0.
        <ls_r>-tcode_cnt = <ls_r>-tcode_cnt + 1.
      ENDIF.
    ENDIF.
  ENDLOOP.

  " Validate TCodes against TSTC and fetch descriptions
  IF gt_tcodes IS NOT INITIAL.
    SELECT tcode, ttext FROM tstct
      INTO TABLE @DATA(lt_tstct)
      FOR ALL ENTRIES IN @gt_tcodes
      WHERE sprsl = @sy-langu
        AND tcode = @gt_tcodes-tcode.

    IF p_chktc = abap_true.
      SELECT tcode FROM tstc
        INTO TABLE @DATA(lt_tstc)
        FOR ALL ENTRIES IN @gt_tcodes
        WHERE tcode = @gt_tcodes-tcode.
    ENDIF.

    LOOP AT gt_tcodes ASSIGNING FIELD-SYMBOL(<ls_tc>).
      " Read description
      IF <ls_tc>-is_valid = abap_true.
        READ TABLE lt_tstct INTO DATA(ls_txt) WITH KEY tcode = <ls_tc>-tcode.
        IF sy-subrc = 0.
          <ls_tc>-ttext = ls_txt-ttext.
        ELSE.
          <ls_tc>-ttext = <ls_tc>-tcode.
        ENDIF.
      ELSE.
        <ls_tc>-ttext = <ls_tc>-tcode.
      ENDIF.

      " Validate existence in TSTC
      IF p_chktc = abap_true AND <ls_tc>-is_valid = abap_true.
        READ TABLE lt_tstc WITH KEY tcode = <ls_tc>-tcode TRANSPORTING NO FIELDS.
        IF sy-subrc <> 0.
          <ls_tc>-is_valid = abap_false.
        ENDIF.
      ENDIF.
    ENDLOOP.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form process_role_generation
*&---------------------------------------------------------------------*
FORM process_role_generation.
  DATA: lt_nodes          TYPE TABLE OF smensapnew,
        lt_texts          TYPE TABLE OF smencust,
        lt_curr_nodes     TYPE TABLE OF agr_shier,
        lt_curr_texts     TYPE TABLE OF agr_shiert,
        lt_tcodes_to_add  TYPE TABLE OF ty_tcode_entry,
        lt_tcodes_to_del  TYPE TABLE OF tcode,
        lt_tcodes_to_keep TYPE TABLE OF tcode,
        lt_bapiret        TYPE TABLE OF bapiret2,
        ls_res            TYPE ty_alv_result,
        ls_stck           TYPE smen_stck,
        lv_obj_num        TYPE numc5,
        lv_exists         TYPE abap_bool,
        lv_dummy_agr      TYPE agr_name,
        lv_invalid_cnt    TYPE i,
        lv_valid_cnt      TYPE i,
        lv_invalid_list   TYPE string,
        lv_tcd_list       TYPE string,
        lv_str_add        TYPE string,
        lv_str_del        TYPE string,
        lv_str_keep       TYPE string,
        lv_target_folder  TYPE menu_num_8,
        lv_target_level   TYPE menu_num_8,
        lv_has_folder     TYPE abap_bool,
        lv_max_id         TYPE menu_num_8,
        lv_max_sort       TYPE menu_num_8,
        lv_err_flag       TYPE char01,
        lv_rc             TYPE sy-subrc,
        lv_parent_chk     TYPE agr_name,
        lv_coll_chk       TYPE char01,
        lv_adj_sum        TYPE string,
        lv_adj_roles      TYPE string,
        lv_adj_err_cnt    TYPE i,
        lv_der_cnt_skp    TYPE i,
        lv_gen_err        TYPE string,
        lv_desc_warn      TYPE string,
        lv_create_desc    TYPE agr_title,
        lv_cur_desc       TYPE agr_title,
        lv_desc_changed   TYPE abap_bool.

  LOOP AT gt_oversized_roles INTO DATA(lv_bad_role).
    CLEAR ls_res.
    ls_res-status   = gc_status_err.
    ls_res-action   = 'ERROR'.
    ls_res-agr_name = lv_bad_role.
    ls_res-message  = |Role name exceeds SAP 30-character limit: '{ lv_bad_role }'.|.
    APPEND ls_res TO gt_results.
  ENDLOOP.

  LOOP AT gt_roles INTO DATA(ls_role).
    CLEAR: ls_res, lt_nodes, lt_texts, lt_bapiret, lv_tcd_list, lv_invalid_cnt,
           lv_invalid_list, lv_valid_cnt, lv_adj_sum, lv_adj_roles,
           lv_adj_err_cnt, lv_der_cnt_skp,
           lv_err_flag, lv_rc, lv_parent_chk, lv_coll_chk, lv_gen_err, lv_desc_warn,
           lv_create_desc, lv_cur_desc, lv_desc_changed.

    lv_create_desc     = COND agr_title( WHEN ls_role-role_desc IS NOT INITIAL
                                         THEN ls_role-role_desc
                                         ELSE ls_role-agr_name ).
    ls_res-agr_name    = ls_role-agr_name.
    ls_res-role_desc   = ls_role-role_desc.
    ls_res-folder_name = lv_create_desc.

    " Categorize TCodes into valid vs invalid
    LOOP AT gt_tcodes INTO DATA(ls_tc) WHERE agr_name = ls_role-agr_name.
      IF lv_tcd_list IS INITIAL.
        lv_tcd_list = ls_tc-tcode.
      ELSE.
        CONCATENATE lv_tcd_list ',' ls_tc-tcode INTO lv_tcd_list SEPARATED BY space.
      ENDIF.
      IF ls_tc-is_valid = abap_false.
        lv_invalid_cnt = lv_invalid_cnt + 1.
        IF lv_invalid_list IS INITIAL.
          lv_invalid_list = ls_tc-tcode.
        ELSE.
          CONCATENATE lv_invalid_list ',' ls_tc-tcode INTO lv_invalid_list SEPARATED BY space.
        ENDIF.
      ELSE.
        lv_valid_cnt = lv_valid_cnt + 1.
      ENDIF.
    ENDLOOP.

    ls_res-invalid_tcodes = lv_invalid_list.

    " Set displayed TCodes & count
    IF lv_tcd_list IS INITIAL.
      ls_res-tcodes    = 'N/A'.
      ls_res-tcode_cnt = 0.
    ELSE.
      ls_res-tcodes    = lv_tcd_list.
      ls_res-tcode_cnt = lv_valid_cnt. " Number of VALID TCodes assigned to the role
    ENDIF.

    " Check if role already exists in SAP & enforce S_USER_AGR BEFORE disclosing metadata
    CLEAR: lv_dummy_agr, lv_parent_chk, lv_coll_chk.
    IF p_test = abap_true.
      AUTHORITY-CHECK OBJECT 'S_USER_AGR'
        ID 'ACT_GROUP' FIELD ls_role-agr_name
        ID 'ACTVT'     FIELD '03'.
      IF sy-subrc <> 0.
        ls_res-status  = gc_status_err.
        ls_res-action  = 'ERROR'.
        ls_res-message = |No authorization for role '{ ls_role-agr_name }' (S_USER_AGR, ACTVT 03).|.
        APPEND ls_res TO gt_results.
        CONTINUE.
      ENDIF.
    ELSE.
      AUTHORITY-CHECK OBJECT 'S_USER_AGR'
        ID 'ACT_GROUP' FIELD ls_role-agr_name
        ID 'ACTVT'     FIELD '02'.
      IF sy-subrc <> 0.
        AUTHORITY-CHECK OBJECT 'S_USER_AGR'
          ID 'ACT_GROUP' FIELD ls_role-agr_name
          ID 'ACTVT'     FIELD '01'.
        IF sy-subrc <> 0.
          ls_res-status  = gc_status_err.
          ls_res-action  = 'ERROR'.
          ls_res-message = |No authorization for role '{ ls_role-agr_name }' (S_USER_AGR, ACTVT 01/02).|.
          APPEND ls_res TO gt_results.
          CONTINUE.
        ENDIF.
      ENDIF.
    ENDIF.

    SELECT SINGLE agr_name, parent_agr FROM agr_define
      INTO ( @lv_dummy_agr, @lv_parent_chk )
      WHERE agr_name = @ls_role-agr_name.
    IF sy-subrc = 0.
      lv_exists = abap_true.
      SELECT SINGLE flag_value FROM agr_flags INTO @lv_coll_chk
        WHERE agr_name = @ls_role-agr_name AND flag_type = 'COLL_AGR'.
      IF sy-subrc = 0 AND lv_coll_chk = 'X'.
        ls_res-status  = gc_status_err.
        ls_res-action  = 'ERROR'.
        ls_res-message = |Role '{ ls_role-agr_name }' is a Composite Role; cannot maintain in Master Role tool.|.
        APPEND ls_res TO gt_results.
        CONTINUE.
      ENDIF.
      IF lv_parent_chk IS NOT INITIAL.
        ls_res-status  = gc_status_err.
        ls_res-action  = 'ERROR'.
        ls_res-message = |Role '{ ls_role-agr_name }' is a Derived Role (Parent: '{ lv_parent_chk }'); edit Master Role instead.|.
        APPEND ls_res TO gt_results.
        CONTINUE.
      ENDIF.
    ELSE.
      lv_exists = abap_false.
    ENDIF.

    " Exact per-role authority check (ACTVT 02 existing / 01 create)
    DATA(lv_req_actvt) = COND activ_auth(
      WHEN p_test = abap_true THEN '03'
      WHEN lv_exists = abap_true THEN '02'
      ELSE '01' ).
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

    " S_USER_TCD check for brand-new roles BEFORE menu/role creation (Simulation & Live)
    IF lv_exists = abap_false AND lv_valid_cnt > 0.
      DATA(lv_tcd_err_new) = ``.
      LOOP AT gt_tcodes INTO ls_tc WHERE agr_name = ls_role-agr_name AND is_valid = abap_true.
        AUTHORITY-CHECK OBJECT 'S_USER_TCD' ID 'TCD' FIELD ls_tc-tcode.
        IF sy-subrc <> 0.
          lv_tcd_err_new = |Missing S_USER_TCD authorization for TCode '{ ls_tc-tcode }'.|.
          EXIT.
        ENDIF.
      ENDLOOP.
      IF lv_tcd_err_new IS NOT INITIAL.
        ls_res-status  = gc_status_err.
        ls_res-action  = 'ERROR'.
        ls_res-message = lv_tcd_err_new.
        APPEND ls_res TO gt_results.
        CONTINUE.
      ENDIF.
    ENDIF.

    " -----------------------------------------------------------------
    " Build Menu Hierarchy Nodes (ONLY with valid TCodes!)
    " Invalid TCodes are excluded to avoid aborting role/menu creation!
    " -----------------------------------------------------------------
    IF lv_valid_cnt > 0.
      DATA(ls_folder_node) = VALUE smensapnew(
        customized = 'X'
        object_id  = '00001'
        parent_id  = '00000'
        menu_level = 1
        reporttype = space
      ).
      APPEND ls_folder_node TO lt_nodes.

      DATA(ls_folder_txt) = VALUE smencust(
        spras     = sy-langu
        object_id = '00001'
        text      = lv_create_desc
      ).
      APPEND ls_folder_txt TO lt_texts.

      IF sy-langu NE 'E'.
        ls_folder_txt-spras = 'E'.
        APPEND ls_folder_txt TO lt_texts.
      ENDIF.

      lv_obj_num = 1.
      " Crucial: ONLY append VALID TCodes!
      LOOP AT gt_tcodes INTO ls_tc WHERE agr_name = ls_role-agr_name AND is_valid = abap_true.
        ADD 1 TO lv_obj_num.

        DATA(ls_tcode_node) = VALUE smensapnew(
          customized = 'X'
          object_id  = lv_obj_num
          parent_id  = '00001'     " Assigned strictly under the Folder!
          menu_level = 2
          reporttype = 'TR'
          report     = ls_tc-tcode
        ).
        APPEND ls_tcode_node TO lt_nodes.

        DATA(ls_tcode_txt) = VALUE smencust(
          spras     = sy-langu
          object_id = lv_obj_num
          text      = ls_tc-ttext
        ).
        APPEND ls_tcode_txt TO lt_texts.

        IF sy-langu NE 'E'.
          ls_tcode_txt-spras = 'E'.
          APPEND ls_tcode_txt TO lt_texts.
        ENDIF.
      ENDLOOP.
    ENDIF.

    " Check whether description differs on an existing role
    IF lv_exists = abap_true AND ls_role-role_desc IS NOT INITIAL.
      SELECT SINGLE text FROM agr_texts INTO @lv_cur_desc
        WHERE agr_name = @ls_role-agr_name AND spras = @sy-langu AND line = '00000'.
      IF sy-subrc <> 0 OR lv_cur_desc <> ls_role-role_desc.
        lv_desc_changed = abap_true.
      ENDIF.
    ENDIF.

    " -----------------------------------------------------------------
    " Branch 1: SIMULATION MODE (TEST RUN)
    " -----------------------------------------------------------------
    IF p_test = abap_true.
      ls_res-status = gc_status_ok.
      ls_res-action = 'SIMULATED'.

      IF lv_exists = abap_true.
        IF p_upd = abap_true.
          " Check existing TCodes in role from agr_tcodes
          SELECT tcode FROM agr_tcodes INTO TABLE @DATA(lt_sim_curr_tcds)
            WHERE agr_name = @ls_role-agr_name AND type = 'TR' AND exclude = @space.

          CLEAR: lt_tcodes_to_add, lt_tcodes_to_del, lt_tcodes_to_keep,
                 lv_str_add, lv_str_del, lv_str_keep.

          " 1. TCodes in CSV -> Add or Keep
          LOOP AT gt_tcodes INTO DATA(ls_sim_tc)
            WHERE agr_name = ls_role-agr_name AND is_valid = abap_true.
            READ TABLE lt_sim_curr_tcds WITH KEY tcode = ls_sim_tc-tcode TRANSPORTING NO FIELDS.
            IF sy-subrc = 0.
              APPEND ls_sim_tc-tcode TO lt_tcodes_to_keep.
              IF lv_str_keep IS INITIAL. lv_str_keep = ls_sim_tc-tcode.
              ELSE. CONCATENATE lv_str_keep ',' ls_sim_tc-tcode INTO lv_str_keep SEPARATED BY space. ENDIF.
            ELSE.
              APPEND ls_sim_tc TO lt_tcodes_to_add.
              IF lv_str_add IS INITIAL. lv_str_add = ls_sim_tc-tcode.
              ELSE. CONCATENATE lv_str_add ',' ls_sim_tc-tcode INTO lv_str_add SEPARATED BY space. ENDIF.
            ENDIF.
          ENDLOOP.

          " 2. TCodes in SAP not in CSV -> Del (Sync Mode) or Keep (Append Mode)
          IF p_sync = abap_true.
            LOOP AT lt_sim_curr_tcds INTO DATA(ls_sim_curr).
              READ TABLE gt_tcodes WITH KEY agr_name = ls_role-agr_name tcode = ls_sim_curr-tcode is_valid = abap_true TRANSPORTING NO FIELDS.
              IF sy-subrc <> 0.
                APPEND ls_sim_curr-tcode TO lt_tcodes_to_del.
                IF lv_str_del IS INITIAL. lv_str_del = ls_sim_curr-tcode.
                ELSE. CONCATENATE lv_str_del ',' ls_sim_curr-tcode INTO lv_str_del SEPARATED BY space. ENDIF.
              ENDIF.
            ENDLOOP.
          ELSE.
            LOOP AT lt_sim_curr_tcds INTO ls_sim_curr.
              READ TABLE gt_tcodes WITH KEY agr_name = ls_role-agr_name tcode = ls_sim_curr-tcode is_valid = abap_true TRANSPORTING NO FIELDS.
              IF sy-subrc <> 0.
                APPEND ls_sim_curr-tcode TO lt_tcodes_to_keep.
              ENDIF.
            ENDLOOP.
          ENDIF.

          ls_res-tcodes_add = lv_str_add.
          ls_res-tcodes_del = lv_str_del.

          " Pre-check S_USER_TCD for TCodes to add in Simulation
          DATA(lv_tcd_err_sim) = ``.
          LOOP AT lt_tcodes_to_add INTO DATA(ls_sim_add_chk).
            AUTHORITY-CHECK OBJECT 'S_USER_TCD' ID 'TCD' FIELD ls_sim_add_chk-tcode.
            IF sy-subrc <> 0.
              lv_tcd_err_sim = |Missing S_USER_TCD authorization to add TCode '{ ls_sim_add_chk-tcode }'.|.
              EXIT.
            ENDIF.
          ENDLOOP.
          IF lv_tcd_err_sim IS NOT INITIAL.
            ls_res-status  = gc_status_err.
            ls_res-action  = 'ERROR'.
            ls_res-message = lv_tcd_err_sim.
            APPEND ls_res TO gt_results.
            CONTINUE.
          ENDIF.

          " Guard: block Two-Way Sync removal when CSV has invalid TCodes
          IF p_sync = abap_true AND lt_tcodes_to_del IS NOT INITIAL AND lv_invalid_cnt > 0.
            ls_res-status  = gc_status_err.
            ls_res-action  = 'ERROR'.
            ls_res-message = |Two-Way Sync aborted to prevent unintended TCode removal: CSV has { lv_invalid_cnt } invalid TCode(s) [{ lv_invalid_list }].|.
            APPEND ls_res TO gt_results.
            CONTINUE.
          ENDIF.

          IF lt_tcodes_to_add IS INITIAL AND lt_tcodes_to_del IS INITIAL.
            DATA: lv_sim_col      TYPE char10,
                  lv_sim_msg      TYPE char200,
                  lv_sim_act      TYPE char01,
                  lv_sim_noa      TYPE char01,
                  lv_sim_rc       TYPE sy-subrc,
                  lv_sim_drift    TYPE abap_bool,
                  lv_sim_star     TYPE string,
                  lv_org_lbl      TYPE string,
                  lt_sim_nodes    TYPE ty_t_agr_shier,
                  lt_sim_texts    TYPE ty_t_agr_shiert,
                  lv_sim_fld_chg  TYPE abap_bool,
                  lv_sim_fld_sum  TYPE string,
                  lv_sim_tgt_desc TYPE agr_title,
                  lv_sim_der_drf  TYPE abap_bool,
                  lv_sim_der_lst  TYPE string.
            CLEAR: lv_sim_col, lv_sim_msg, lv_sim_act, lv_sim_noa, lv_sim_drift, lv_sim_star,
                   lt_sim_nodes, lt_sim_texts, lv_sim_fld_chg, lv_sim_fld_sum,
                   lv_sim_tgt_desc, lv_sim_der_drf, lv_sim_der_lst.
            lv_sim_rc  = 1.
            lv_org_lbl = COND #( WHEN p_orgdef = abap_true THEN `'-1'` ELSE `'*'` ).
            IF ls_role-role_desc IS NOT INITIAL.
              lv_sim_tgt_desc = ls_role-role_desc.
            ELSE.
              SELECT SINGLE text FROM agr_texts INTO @lv_sim_tgt_desc
                WHERE agr_name = @ls_role-agr_name AND spras = @sy-langu AND line = '00000'.
              IF sy-subrc <> 0 OR lv_sim_tgt_desc IS INITIAL.
                lv_sim_tgt_desc = ls_role-agr_name.
              ENDIF.
            ENDIF.
            CALL FUNCTION 'PRGN_STRU_LOAD_NODES'
              EXPORTING
                activity_group = ls_role-agr_name
              TABLES
                i_nodes_out    = lt_sim_nodes
                i_texts_out    = lt_sim_texts
              EXCEPTIONS
                OTHERS         = 1.
            IF sy-subrc = 0 AND lt_sim_nodes IS NOT INITIAL.
              PERFORM normalize_single_folder_menu USING    lv_sim_tgt_desc
                                                   CHANGING lt_sim_nodes lt_sim_texts
                                                            lv_sim_fld_chg lv_sim_fld_sum.
            ENDIF.
            IF p_genprf = abap_true.
              CALL FUNCTION 'PRGN_CHECK_PROFILE_STATUS'
                EXPORTING
                  activity_group        = ls_role-agr_name
                IMPORTING
                  message_text          = lv_sim_msg
                  recommended_action    = lv_sim_act
                  led_color             = lv_sim_col
                  no_authorization_data = lv_sim_noa
                EXCEPTIONS
                  OTHERS                = 1.
              lv_sim_rc = sy-subrc.
            ENDIF.
            PERFORM check_master_org_drift USING ls_role-agr_name CHANGING lv_sim_drift.
            DATA(lv_sim_need_prof) = xsdbool(
              p_genprf = abap_true
              AND ( ( lv_sim_rc = 0 AND lv_sim_col <> 'GREEN'
                      AND NOT ( lt_tcodes_to_keep IS INITIAL AND lv_sim_noa = 'X' ) )
                    OR lv_sim_drift = abap_true ) ).
            IF lv_sim_need_prof = abap_false AND p_adjder = abap_true AND p_genprf = abap_true.
              PERFORM check_derived_auth_drift USING    ls_role-agr_name
                                               CHANGING lv_sim_der_drf lv_sim_der_lst.
            ENDIF.
            IF lv_desc_changed = abap_true OR lv_sim_fld_chg = abap_true
               OR lv_sim_need_prof = abap_true OR lv_sim_der_drf = abap_true.
              ls_res-status  = gc_status_ok.
              ls_res-action  = 'SIMULATED'.
              ls_res-message = |Simulation OK: Role menu TCodes match ({ lines( lt_tcodes_to_keep ) } valid TCodes).|.
              IF lv_desc_changed = abap_true.
                ls_res-message = |{ ls_res-message } Would update role description.|.
              ENDIF.
              IF lv_sim_fld_chg = abap_true.
                ls_res-message = |{ ls_res-message } Menu: { lv_sim_fld_sum }.|.
              ENDIF.
              IF lv_sim_need_prof = abap_true.
                lv_sim_star = COND #( WHEN p_star = abap_true THEN `fill all open auths with '*' and ` ELSE `` ).
                IF lv_sim_drift = abap_true.
                  ls_res-message = |{ ls_res-message } Would normalize Master orgs to { lv_org_lbl }, { lv_sim_star }compile Master profile.|.
                ELSE.
                  ls_res-message = |{ ls_res-message } Profile is { lv_sim_col } (action '{ lv_sim_act }'); would { lv_sim_star }compile Master profile.|.
                ENDIF.
              ENDIF.
              IF lv_sim_der_drf = abap_true.
                ls_res-derived_roles = lv_sim_der_lst.
                ls_res-message = |{ ls_res-message } Derived role(s) out-of-sync with Master [{ lv_sim_der_lst }]; would adjust (Master is authoritative; derived-only manual objects kept).|.
              ENDIF.
            ELSE.
              ls_res-status  = gc_status_ok.
              ls_res-action  = 'UP-TO-DATE'.
              ls_res-message = |Simulation: Role menu, single folder, and derived roles already up-to-date ({ lines( lt_tcodes_to_keep ) } valid TCodes). No changes needed.|.
            ENDIF.
            IF lv_sim_need_prof = abap_true AND p_adjder = abap_true.
              SELECT agr_name FROM agr_define INTO TABLE @DATA(lt_sim_der_u)
                WHERE parent_agr = @ls_role-agr_name
                ORDER BY agr_name.
              IF lt_sim_der_u IS NOT INITIAL.
                DATA(lv_sim_der_u) = ``.
                LOOP AT lt_sim_der_u INTO DATA(ls_sdu).
                  IF lv_sim_der_u IS INITIAL. lv_sim_der_u = ls_sdu-agr_name.
                  ELSE. CONCATENATE lv_sim_der_u ',' ls_sdu-agr_name INTO lv_sim_der_u SEPARATED BY space. ENDIF.
                ENDLOOP.
                ls_res-derived_roles = lv_sim_der_u.
                ls_res-message = |{ ls_res-message } Would adjust { lines( lt_sim_der_u ) } child derived role(s) [{ lv_sim_der_u }] (preserving org levels & derived-only manual objects).|.
              ENDIF.
            ENDIF.
          ELSE.
            DATA(lv_sim_upd_olbl) = COND string( WHEN p_orgdef = abap_true THEN `'-1'` ELSE `'*'` ).
            ls_res-status  = gc_status_ok.
            ls_res-action  = 'SIMULATED'.
            ls_res-message = |Simulation OK: Would add { lines( lt_tcodes_to_add ) } [{ lv_str_add }], |
                          && |remove { lines( lt_tcodes_to_del ) } [{ lv_str_del }], |
                          && |keep { lines( lt_tcodes_to_keep ) } TCode(s); Master orgs -> { lv_sim_upd_olbl }.|.

            IF p_adjder = abap_true.
              SELECT agr_name FROM agr_define INTO TABLE @DATA(lt_sim_der)
                WHERE parent_agr = @ls_role-agr_name
                ORDER BY agr_name.
              IF lt_sim_der IS NOT INITIAL.
                DATA(lv_sim_der_str) = ``.
                LOOP AT lt_sim_der INTO DATA(ls_sd).
                  IF lv_sim_der_str IS INITIAL. lv_sim_der_str = ls_sd-agr_name.
                  ELSE. CONCATENATE lv_sim_der_str ',' ls_sd-agr_name INTO lv_sim_der_str SEPARATED BY space. ENDIF.
                ENDLOOP.
                ls_res-derived_roles = lv_sim_der_str.
                ls_res-message = |{ ls_res-message } Would adjust { lines( lt_sim_der ) } child derived role(s) [{ lv_sim_der_str }] (preserving org levels).|.
                IF p_genprf = abap_false.
                  ls_res-status  = gc_status_warn.
                  ls_res-message = |{ ls_res-message } Note: Auto-Generate Auth Profiles is off; child auth merge requires profile rebuild.|.
                ENDIF.
              ENDIF.
            ENDIF.
          ENDIF.

          IF lv_invalid_cnt > 0.
            ls_res-status  = gc_status_warn.
            ls_res-message = |Warning: { lv_invalid_cnt } TCode(s) not in TSTC: [{ lv_invalid_list }] (excluded). { ls_res-message }|.
          ENDIF.

        ELSE.
          ls_res-status  = gc_status_warn.
          ls_res-action  = 'SKIPPED'.
          ls_res-message = |Role already exists. Skipping because Update Existing Roles is unchecked.|.
          IF lv_invalid_cnt > 0.
            ls_res-message = |Warning: { lv_invalid_cnt } TCode(s) not in TSTC: [{ lv_invalid_list }] (excluded). { ls_res-message }|.
          ENDIF.
        ENDIF.

      ELSE.
        " New role simulation
        IF lv_valid_cnt = 0.
          IF lv_invalid_cnt > 0.
            ls_res-status  = gc_status_warn.
            ls_res-action  = 'SIMULATED'.
            ls_res-message = |Warning: { lv_invalid_cnt } TCode(s) not in TSTC: [{ lv_invalid_list }] (excluded). Would create role without menu.|.
          ELSE.
            ls_res-status  = gc_status_warn.
            ls_res-action  = 'SIMULATED'.
            ls_res-message = |Warning: Role has no TCodes (N/A). Would create Master role without menu.|.
          ENDIF.
        ELSE.
          ls_res-action  = 'SIMULATED'.
          DATA(lv_sim_olbl) = COND string( WHEN p_orgdef = abap_true THEN `'-1'` ELSE `'*'` ).
          ls_res-message = |Simulation OK: Would create Master role with folder '{ lv_create_desc }' and { lv_valid_cnt } valid TCodes|
                        && COND string(
                             WHEN p_genprf = abap_true AND p_star = abap_true
                             THEN |; Master orgs set to { lv_sim_olbl }; Open auths filled with '*'.|
                             WHEN p_genprf = abap_true
                             THEN |; Master orgs set to { lv_sim_olbl }.|
                             ELSE | (menu only; auth profile/org levels skipped).| ).
          IF lv_invalid_cnt > 0.
            ls_res-status  = gc_status_warn.
            ls_res-message = |Warning: { lv_invalid_cnt } TCode(s) not in TSTC: [{ lv_invalid_list }] (excluded). { ls_res-message }|.
          ENDIF.
        ENDIF.
      ENDIF.

      APPEND ls_res TO gt_results.
      CONTINUE.
    ENDIF.

    " -----------------------------------------------------------------
    " Branch 2: ACTUAL EXECUTION
    " -----------------------------------------------------------------
    IF lv_exists = abap_false.
      " 2A. CREATE NEW MASTER ROLE
      IF lv_valid_cnt = 0.
        " Role has no valid TCodes (e.g. N/A or all were invalid in TSTC)
        CLEAR lt_bapiret.
        CALL FUNCTION 'PRGN_RFC_CREATE_AGR_MULTIPLE'
          EXPORTING
            activity_group      = ls_role-agr_name
            activity_group_text = lv_create_desc
            no_dialog           = 'X'
          TABLES
            return              = lt_bapiret
          EXCEPTIONS
            OTHERS              = 1.
        lv_rc = sy-subrc.

        DATA(lv_crt_m_err) = xsdbool( lv_rc <> 0 ).
        LOOP AT lt_bapiret INTO DATA(ls_cm_chk) WHERE type CA 'EAX'.
          lv_crt_m_err = abap_true.
          EXIT.
        ENDLOOP.

        IF lv_crt_m_err = abap_false.
          PERFORM set_org_levels_default USING ls_role-agr_name abap_false abap_false CHANGING lv_gen_err.

          PERFORM set_role_description USING ls_role-agr_name lv_create_desc abap_false
                                       CHANGING lv_desc_warn.
          COMMIT WORK AND WAIT.

          ls_res-action = 'CREATED'.
          IF lv_invalid_cnt > 0.
            ls_res-status  = gc_status_warn.
            ls_res-message = |Warning: { lv_invalid_cnt } TCode(s) not in TSTC: [{ lv_invalid_list }] (excluded). Role created without menu.|.
          ELSE.
            ls_res-status  = gc_status_warn.
            ls_res-message = |Warning: Role created without TCodes (N/A) and no menu.|.
          ENDIF.
          IF lv_gen_err IS NOT INITIAL.
            ls_res-message = |{ ls_res-message } Org warning: { lv_gen_err }|.
          ENDIF.
          IF lv_desc_warn IS NOT INITIAL.
            ls_res-message = |{ ls_res-message } Description warning: { lv_desc_warn }|.
          ENDIF.
        ELSE.
          ROLLBACK WORK.
          CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
          ls_res-status  = gc_status_err.
          ls_res-action  = 'ERROR'.
          PERFORM format_bapi_message USING lt_bapiret CHANGING ls_res-message.
          IF ls_res-message IS INITIAL.
            ls_res-message = |Failed to create role definition (sy-subrc = { lv_rc }).|.
          ENDIF.
        ENDIF.

      ELSE.
        " Role has at least 1 valid TCode -> Create role with folder and valid TCodes
        DATA: lv_only_tc TYPE char01 VALUE space.
        CLEAR: lv_only_tc, lt_bapiret.
        IF p_genprf = abap_false.
          lv_only_tc = 'X'.
        ENDIF.

        CALL FUNCTION 'PRGN_RFC_CREATE_ACTIVITY_GROUP'
          EXPORTING
            activity_group                = ls_role-agr_name
            activity_group_text           = lv_create_desc
            org_levels_with_star          = space   " Master role: DO NOT fill orgs with '*'
            unmaintained_fields_with_star = space
            only_tcode_assignment         = lv_only_tc
            no_dialog                     = 'X'
          TABLES
            hierarchy_nodes               = lt_nodes
            hierarchy_texts               = lt_texts
            return                        = lt_bapiret
          EXCEPTIONS
            activity_group_already_exists = 1
            activity_group_enqueued       = 2
            namespace_problem             = 3
            illegal_characters            = 4
            error_when_creating_actgroup  = 5
            profile_name_exists           = 6
            profile_not_in_namespace      = 7
            no_auth_data_selected         = 8
            illegal_tcodes                = 9
            not_authorized                = 10
            profgen_tables_not_updated    = 11
            error_when_generating_profile = 12
            error_message                 = 13
            OTHERS                        = 14.
        lv_rc = sy-subrc.

        DATA(lv_crt_ag_err) = abap_false.
        IF lv_rc <> 0 AND lv_rc <> 11 AND lv_rc <> 12.
          lv_crt_ag_err = abap_true.
        ELSEIF lv_rc = 0.
          LOOP AT lt_bapiret INTO DATA(ls_ca_chk) WHERE type CA 'EAX'.
            lv_crt_ag_err = abap_true.
            EXIT.
          ENDLOOP.
        ENDIF.

        IF lv_crt_ag_err = abap_false.
          IF p_genprf = abap_true.
            DATA(lv_need_reb) = xsdbool( lv_rc = 11 ).
            PERFORM generate_master_role_profile USING ls_role-agr_name lv_need_reb abap_false CHANGING lv_gen_err.
          ELSE.
            PERFORM set_org_levels_default USING ls_role-agr_name abap_false abap_false CHANGING lv_gen_err.
          ENDIF.

          PERFORM set_role_description USING ls_role-agr_name lv_create_desc abap_false
                                       CHANGING lv_desc_warn.
          COMMIT WORK AND WAIT.

          ls_res-status  = COND #( WHEN lv_gen_err IS NOT INITIAL OR lv_desc_warn IS NOT INITIAL
                                   THEN gc_status_warn ELSE gc_status_ok ).
          ls_res-action  = 'CREATED'.
          IF lv_gen_err IS INITIAL.
            DATA(lv_crt_olbl) = COND string( WHEN p_orgdef = abap_true THEN `'-1'` ELSE `'*'` ).
            IF p_genprf = abap_true AND p_star = abap_true.
              ls_res-message = |Master role created. Folder '{ lv_create_desc }' populated with { lv_valid_cnt } valid TCodes; Master orgs set to { lv_crt_olbl }; Open auths filled with '*'.|.
            ELSEIF p_genprf = abap_true.
              ls_res-message = |Master role created. Folder '{ lv_create_desc }' populated with { lv_valid_cnt } valid TCodes; Master orgs set to { lv_crt_olbl }.|.
            ELSE.
              ls_res-message = |Master role menu created. Folder '{ lv_create_desc }' populated with { lv_valid_cnt } valid TCodes (no auth profile/org levels generated).|.
            ENDIF.
          ELSE.
            ls_res-message = |Master role created. Folder '{ lv_create_desc }' populated with { lv_valid_cnt } valid TCodes. Profile/Org warning: { lv_gen_err }|.
          ENDIF.
          IF lv_desc_warn IS NOT INITIAL.
            ls_res-message = |{ ls_res-message } Description warning: { lv_desc_warn }|.
          ENDIF.
          IF lv_invalid_cnt > 0.
            ls_res-status  = gc_status_warn.
            ls_res-message = |Warning: { lv_invalid_cnt } TCode(s) not in TSTC: [{ lv_invalid_list }] (excluded). { ls_res-message }|.
          ENDIF.
        ELSE.
          ROLLBACK WORK.
          CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
          ls_res-status  = gc_status_err.
          ls_res-action  = 'ERROR'.
          PERFORM format_bapi_message USING lt_bapiret CHANGING ls_res-message.
          IF ls_res-message IS INITIAL.
            ls_res-message = |Role creation failed with exception sy-subrc = { lv_rc }.|.
          ENDIF.
          SELECT SINGLE agr_name FROM agr_define INTO @DATA(lv_shell_chk)
            WHERE agr_name = @ls_role-agr_name.
          IF sy-subrc = 0.
            ls_res-message = |{ ls_res-message } (Note: role shell already committed by SAP RFC).|.
          ENDIF.
        ENDIF.
      ENDIF.

    ELSE.
      " 2B. ROLE ALREADY EXISTS
      IF p_upd = abap_false.
        ls_res-status  = gc_status_warn.
        ls_res-action  = 'SKIPPED'.
        ls_res-message = 'Role already exists. Skipping (Update option not enabled).'.
        IF lv_invalid_cnt > 0.
          ls_res-message = |Warning: { lv_invalid_cnt } TCode(s) not in TSTC: [{ lv_invalid_list }] (excluded). { ls_res-message }|.
        ENDIF.
      ELSE.
        " TOCTOU Prevention (HIGH-03): Enqueue role BEFORE reading existing menu hierarchy
        CLEAR: lt_curr_nodes, lt_curr_texts, lt_tcodes_to_add, lt_tcodes_to_del, lt_tcodes_to_keep,
               lv_str_add, lv_str_del, lv_str_keep.

        CALL FUNCTION 'PRGN_ACTIVITY_GROUP_ENQUEUE'
          EXPORTING
            activity_group = ls_role-agr_name
            chk_setting    = space
            no_dialog      = 'X'
          EXCEPTIONS
            foreign_lock            = 1
            system_error            = 2
            transport_check_problem = 3
            OTHERS                  = 4.
        IF sy-subrc <> 0.
          ls_res-status  = gc_status_err.
          ls_res-action  = 'ERROR'.
          ls_res-message = |Role '{ ls_role-agr_name }' is locked before menu read (rc={ sy-subrc }).|.
          APPEND ls_res TO gt_results.
          CONTINUE.
        ENDIF.

        CALL FUNCTION 'PRGN_STRU_LOAD_NODES'
          EXPORTING
            activity_group = ls_role-agr_name
          TABLES
            i_nodes_out    = lt_curr_nodes
            i_texts_out    = lt_curr_texts
          EXCEPTIONS
            OTHERS         = 1.
        lv_rc = sy-subrc.
        IF lv_rc <> 0.
          CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
            EXPORTING
              activity_group = ls_role-agr_name
            EXCEPTIONS
              OTHERS         = 0.
          ls_res-status  = gc_status_err.
          ls_res-action  = 'ERROR'.
          ls_res-message = |Failed to load existing menu nodes for '{ ls_role-agr_name }' (sy-subrc = { lv_rc }); aborted to prevent overwrite.|.
          APPEND ls_res TO gt_results.
          CONTINUE.
        ENDIF.

        SELECT tcode FROM agr_tcodes INTO TABLE @DATA(lt_curr_tcds)
          WHERE agr_name = @ls_role-agr_name AND type = 'TR' AND exclude = @space.

        " 1. Identify TCodes to Add vs Keep from CSV
        LOOP AT gt_tcodes INTO DATA(ls_chk_tc) WHERE agr_name = ls_role-agr_name AND is_valid = abap_true.
          READ TABLE lt_curr_tcds WITH KEY tcode = ls_chk_tc-tcode TRANSPORTING NO FIELDS.
          IF sy-subrc = 0.
            APPEND ls_chk_tc-tcode TO lt_tcodes_to_keep.
            IF lv_str_keep IS INITIAL. lv_str_keep = ls_chk_tc-tcode.
            ELSE. CONCATENATE lv_str_keep ',' ls_chk_tc-tcode INTO lv_str_keep SEPARATED BY space. ENDIF.
          ELSE.
            APPEND ls_chk_tc TO lt_tcodes_to_add.
            IF lv_str_add IS INITIAL. lv_str_add = ls_chk_tc-tcode.
            ELSE. CONCATENATE lv_str_add ',' ls_chk_tc-tcode INTO lv_str_add SEPARATED BY space. ENDIF.
          ENDIF.
        ENDLOOP.

        " 2. Identify TCodes to Delete (exist in SAP role but NOT in incoming CSV) - Sync Mode only
        IF p_sync = abap_true.
          LOOP AT lt_curr_tcds INTO DATA(ls_c_tc).
            READ TABLE gt_tcodes WITH KEY agr_name = ls_role-agr_name tcode = ls_c_tc-tcode is_valid = abap_true TRANSPORTING NO FIELDS.
            IF sy-subrc <> 0.
              APPEND ls_c_tc-tcode TO lt_tcodes_to_del.
              IF lv_str_del IS INITIAL. lv_str_del = ls_c_tc-tcode.
              ELSE. CONCATENATE lv_str_del ',' ls_c_tc-tcode INTO lv_str_del SEPARATED BY space. ENDIF.
            ENDIF.
          ENDLOOP.
        ELSE.
          LOOP AT lt_curr_tcds INTO ls_c_tc.
            READ TABLE gt_tcodes WITH KEY agr_name = ls_role-agr_name tcode = ls_c_tc-tcode is_valid = abap_true TRANSPORTING NO FIELDS.
            IF sy-subrc <> 0.
              APPEND ls_c_tc-tcode TO lt_tcodes_to_keep.
            ENDIF.
          ENDLOOP.
        ENDIF.

        ls_res-tcodes_add = lv_str_add.
        ls_res-tcodes_del = lv_str_del.

        " Guard: enforce S_USER_TCD on all TCodes to add before saving menu
        DATA(lv_tcd_err_live) = ``.
        LOOP AT lt_tcodes_to_add INTO DATA(ls_live_add_chk).
          AUTHORITY-CHECK OBJECT 'S_USER_TCD' ID 'TCD' FIELD ls_live_add_chk-tcode.
          IF sy-subrc <> 0.
            lv_tcd_err_live = |Missing S_USER_TCD authorization to add TCode '{ ls_live_add_chk-tcode }'.|.
            EXIT.
          ENDIF.
        ENDLOOP.
        IF lv_tcd_err_live IS NOT INITIAL.
          CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
            EXPORTING
              activity_group = ls_role-agr_name
            EXCEPTIONS
              OTHERS         = 0.
          ls_res-status  = gc_status_err.
          ls_res-action  = 'ERROR'.
          ls_res-message = lv_tcd_err_live.
          APPEND ls_res TO gt_results.
          CONTINUE.
        ENDIF.

        " Guard: block Two-Way Sync removal when CSV has invalid TCodes
        IF p_sync = abap_true AND lt_tcodes_to_del IS NOT INITIAL AND lv_invalid_cnt > 0.
          CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
            EXPORTING
              activity_group = ls_role-agr_name
            EXCEPTIONS
              OTHERS         = 0.
          ls_res-status  = gc_status_err.
          ls_res-action  = 'ERROR'.
          ls_res-message = |Two-Way Sync aborted to prevent unintended TCode removal: CSV has { lv_invalid_cnt } invalid TCode(s) [{ lv_invalid_list }].|.
          APPEND ls_res TO gt_results.
          CONTINUE.
        ENDIF.

        " 3. Case A: Role had no menu at all currently
        IF lt_curr_nodes IS INITIAL.
          IF lv_valid_cnt = 0.
            CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
              EXPORTING
                activity_group = ls_role-agr_name
              EXCEPTIONS
                OTHERS         = 0.
            IF lv_desc_changed = abap_true.
              PERFORM set_role_description USING ls_role-agr_name ls_role-role_desc abap_true
                                           CHANGING lv_desc_warn.
              IF lv_desc_warn IS NOT INITIAL AND lv_desc_warn NP '[W]*'.
                ls_res-status  = gc_status_err.
                ls_res-action  = 'ERROR'.
                ls_res-message = |Failed to update role description: { lv_desc_warn }|.
              ELSE.
                " PRGN_RFC_CHANGE_TEXTS already updates AGR_DEFINE timestamp and commits under its own lock
                ls_res-status  = COND #( WHEN lv_desc_warn IS NOT INITIAL THEN gc_status_warn ELSE gc_status_ok ).
                ls_res-action  = 'UPDATED'.
                ls_res-message = 'Role had no menu and no valid TCodes; updated role description.'.
                IF lv_desc_warn IS NOT INITIAL.
                  ls_res-message = |{ ls_res-message } Description warning: { lv_desc_warn }|.
                ENDIF.
              ENDIF.
            ELSE.
              ls_res-status  = gc_status_warn.
              ls_res-action  = 'UP-TO-DATE'.
              ls_res-message = 'Role exists without menu and no valid TCodes in CSV. No changes applied.'.
            ENDIF.
            IF ls_res-status <> gc_status_err AND p_genprf = abap_true.
              DATA: lv_ca_col   TYPE char10,
                    lv_ca_msg   TYPE char200,
                    lv_ca_act   TYPE char01,
                    lv_ca_noa   TYPE char01,
                    lv_ca_rc    TYPE sy-subrc,
                    lv_ca_drift TYPE abap_bool.
              CLEAR: lv_ca_col, lv_ca_msg, lv_ca_act, lv_ca_noa, lv_ca_drift, lv_gen_err.
              CALL FUNCTION 'PRGN_CHECK_PROFILE_STATUS'
                EXPORTING
                  activity_group        = ls_role-agr_name
                IMPORTING
                  message_text          = lv_ca_msg
                  recommended_action    = lv_ca_act
                  led_color             = lv_ca_col
                  no_authorization_data = lv_ca_noa
                EXCEPTIONS
                  OTHERS                = 1.
              lv_ca_rc = sy-subrc.
              PERFORM check_master_org_drift USING ls_role-agr_name CHANGING lv_ca_drift.
              IF ( lv_ca_rc = 0 AND lv_ca_col <> 'GREEN' AND lv_ca_noa <> 'X' )
                 OR ( lv_ca_drift = abap_true AND lv_ca_noa <> 'X' ).
                DATA(lv_ca_reb) = xsdbool( lv_ca_rc = 0 AND ( lv_ca_act = 'M' OR lv_ca_act = 'N' OR lv_ca_col = 'RED' ) ).
                PERFORM generate_master_role_profile USING ls_role-agr_name lv_ca_reb abap_true CHANGING lv_gen_err.
                CLEAR: lv_adj_err_cnt, lv_der_cnt_skp, lv_adj_roles, lv_adj_sum.
                IF p_adjder = abap_true AND lv_gen_err IS INITIAL.
                  PERFORM adjust_derived_roles USING ls_role-agr_name CHANGING lv_adj_roles lv_adj_sum lv_adj_err_cnt.
                  ls_res-derived_roles = lv_adj_roles.
                ELSEIF p_adjder = abap_true.
                  SELECT COUNT(*) FROM agr_define INTO @lv_der_cnt_skp
                    WHERE parent_agr = @ls_role-agr_name.
                ENDIF.
                ls_res-action = 'UPDATED'.
                IF lv_gen_err IS NOT INITIAL.
                  ls_res-status  = gc_status_warn.
                  ls_res-message = |Role had no menu; profile/org warning: { lv_gen_err }|.
                ELSEIF lv_adj_err_cnt > 0 OR lv_der_cnt_skp > 0.
                  ls_res-status  = gc_status_warn.
                  ls_res-message = |Role had no menu; Master profile compiled to GREEN{ COND string( WHEN p_star = abap_true THEN ` (open auths filled with '*')` ELSE `` ) }.|.
                ELSE.
                  ls_res-status  = COND #( WHEN lv_desc_changed = abap_true AND lv_desc_warn IS NOT INITIAL THEN gc_status_warn ELSE gc_status_ok ).
                  ls_res-message = |Role had no menu; Master profile compiled to GREEN{ COND string( WHEN p_star = abap_true THEN ` (open auths filled with '*')` ELSE `` ) }.|.
                ENDIF.
                IF lv_desc_changed = abap_true.
                  ls_res-message = |Updated role description. { ls_res-message }|.
                  IF lv_desc_warn IS NOT INITIAL.
                    ls_res-message = |{ ls_res-message } Description warning: { lv_desc_warn }|.
                  ENDIF.
                ENDIF.
                IF lv_adj_sum IS NOT INITIAL.
                  CONCATENATE ls_res-message lv_adj_sum INTO ls_res-message SEPARATED BY space.
                ENDIF.
                IF lv_der_cnt_skp > 0.
                  ls_res-message = |{ ls_res-message } Skipped adjusting { lv_der_cnt_skp } derived role(s) due to Master profile/org failure.|.
                ENDIF.
              ENDIF.
            ENDIF.
            IF lv_invalid_cnt > 0.
              IF ls_res-status = gc_status_ok.
                ls_res-status = gc_status_warn.
              ENDIF.
              ls_res-message = |Warning: { lv_invalid_cnt } TCode(s) not in TSTC: [{ lv_invalid_list }] (excluded). { ls_res-message }|.
            ENDIF.
          ELSE.
            " Create initial menu via PRGN_STRU_SAVE_NODES (agr_shier/agr_shiert) under continuous lock
            " Note: OBJECT_ID=1 is SAP's implicit virtual root in AGR_HIER/AGR_SHIER; first real folder must be >= 2 with PARENT_ID=1.
            DATA: lt_init_nodes TYPE STANDARD TABLE OF agr_shier,
                  lt_init_texts TYPE STANDARD TABLE OF agr_shiert,
                  lv_init_id    TYPE menu_num_8,
                  lv_init_sort  TYPE menu_num_8.
            CLEAR: lt_init_nodes, lt_init_texts, lv_init_sort.
            lv_init_id = 2.

            APPEND VALUE agr_shier(
              object_id  = lv_init_id
              parent_id  = 1
              menu_level = 1
              sort_order = 10
              folder     = 'X'
            ) TO lt_init_nodes.

            DATA(ls_init_ftxt) = VALUE agr_shiert(
              object_id = lv_init_id
              spras     = sy-langu
              text      = lv_create_desc
            ).
            APPEND ls_init_ftxt TO lt_init_texts.
            IF sy-langu NE 'E'.
              ls_init_ftxt-spras = 'E'.
              APPEND ls_init_ftxt TO lt_init_texts.
            ENDIF.

            LOOP AT gt_tcodes INTO DATA(ls_init_tc)
              WHERE agr_name = ls_role-agr_name AND is_valid = abap_true.
              lv_init_id   = lv_init_id + 1.
              lv_init_sort = lv_init_sort + 10.
              DATA(ls_init_node) = VALUE agr_shier(
                object_id  = lv_init_id
                parent_id  = 2
                menu_level = 2
                sort_order = lv_init_sort
              ).
              CLEAR ls_stck.
              ls_stck-reporttype   = 'TR'.
              ls_stck-report       = ls_init_tc-tcode.
              ls_init_node-string1 = ls_stck.
              APPEND ls_init_node TO lt_init_nodes.

              DATA(ls_init_ttxt) = VALUE agr_shiert(
                object_id = lv_init_id
                spras     = sy-langu
                text      = ls_init_tc-ttext
              ).
              APPEND ls_init_ttxt TO lt_init_texts.
              IF sy-langu NE 'E'.
                ls_init_ttxt-spras = 'E'.
                APPEND ls_init_ttxt TO lt_init_texts.
              ENDIF.
            ENDLOOP.

            CLEAR: lv_err_flag, lt_bapiret.
            CALL FUNCTION 'PRGN_STRU_SAVE_NODES'
              EXPORTING
                activity_group    = ls_role-agr_name
                use_global_tables = space
                enqueue           = space
                no_commit         = 'X'
              IMPORTING
                error_flag        = lv_err_flag
              TABLES
                menu_hierarchy    = lt_init_nodes
                menu_texts        = lt_init_texts
                return            = lt_bapiret
              EXCEPTIONS
                not_authorized          = 1
                activity_group_enqueued = 2
                OTHERS                  = 3.
            lv_rc = sy-subrc.

            " Persist the menu change while still holding the role lock, BEFORE dequeue and profile
            " generation: generate_master_role_profile / set_org_levels_default issue ROLLBACK WORK on
            " failure, which would otherwise silently discard the uncommitted menu save.
            IF lv_rc = 0 AND lv_err_flag IS INITIAL.
              COMMIT WORK AND WAIT.
            ENDIF.

            CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
              EXPORTING
                activity_group = ls_role-agr_name
              EXCEPTIONS
                OTHERS         = 0.

            IF lv_rc = 0 AND lv_err_flag IS INITIAL.
              IF p_genprf = abap_true.
                PERFORM generate_master_role_profile USING ls_role-agr_name abap_true abap_true CHANGING lv_gen_err.
              ELSE.
                PERFORM set_org_levels_default USING ls_role-agr_name abap_false abap_true CHANGING lv_gen_err.
              ENDIF.
              IF lv_desc_changed = abap_true.
                PERFORM set_role_description USING ls_role-agr_name ls_role-role_desc abap_true
                                             CHANGING lv_desc_warn.
              ENDIF.
              COMMIT WORK AND WAIT.

              CLEAR: lv_adj_err_cnt, lv_der_cnt_skp.
              IF p_adjder = abap_true AND p_genprf = abap_true AND lv_gen_err IS INITIAL.
                PERFORM adjust_derived_roles USING ls_role-agr_name CHANGING lv_adj_roles lv_adj_sum lv_adj_err_cnt.
                ls_res-derived_roles = lv_adj_roles.
              ELSEIF p_adjder = abap_true.
                SELECT COUNT(*) FROM agr_define INTO @lv_der_cnt_skp
                  WHERE parent_agr = @ls_role-agr_name.
              ENDIF.

              ls_res-status  = COND #( WHEN lv_adj_err_cnt > 0 OR lv_gen_err IS NOT INITIAL
                                            OR lv_desc_warn IS NOT INITIAL OR lv_der_cnt_skp > 0
                                       THEN gc_status_warn ELSE gc_status_ok ).
              ls_res-action  = 'UPDATED'.
              IF lv_gen_err IS INITIAL.
                DATA(lv_ca_olbl) = COND string( WHEN p_orgdef = abap_true THEN `'-1'` ELSE `'*'` ).
                ls_res-message = |Role had no menu. Created menu folder '{ lv_create_desc }' with { lv_valid_cnt } valid TCodes; Master orgs set to { lv_ca_olbl }.|.
              ELSE.
                ls_res-message = |Role had no menu. Created menu folder '{ lv_create_desc }' with { lv_valid_cnt } valid TCodes. Profile/Org warning: { lv_gen_err }|.
              ENDIF.
              IF lv_desc_warn IS NOT INITIAL.
                ls_res-message = |{ ls_res-message } Description warning: { lv_desc_warn }|.
              ENDIF.
              IF lv_adj_sum IS NOT INITIAL.
                CONCATENATE ls_res-message lv_adj_sum INTO ls_res-message SEPARATED BY space.
              ENDIF.
              IF lv_der_cnt_skp > 0 AND p_genprf = abap_true.
                ls_res-message = |{ ls_res-message } Skipped adjusting { lv_der_cnt_skp } derived role(s) due to Master profile/org failure.|.
              ELSEIF lv_der_cnt_skp > 0.
                ls_res-message = |{ ls_res-message } Skipped adjusting { lv_der_cnt_skp } derived role(s): requires Auto-Generate Auth Profiles = 'X' before derivation.|.
              ENDIF.
              IF lv_invalid_cnt > 0.
                ls_res-status  = gc_status_warn.
                ls_res-message = |Warning: { lv_invalid_cnt } TCode(s) not in TSTC: [{ lv_invalid_list }] (excluded). { ls_res-message }|.
              ENDIF.
            ELSE.
              ROLLBACK WORK.
              CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
              ls_res-status  = gc_status_err.
              ls_res-action  = 'ERROR'.
              PERFORM format_bapi_message USING lt_bapiret CHANGING ls_res-message.
              IF ls_res-message IS INITIAL.
                ls_res-message = |Failed to initialize role menu (rc={ lv_rc }, flag={ lv_err_flag }).|.
              ENDIF.
            ENDIF.
          ENDIF.

        " 4. Case B: Role already has menu structure
        ELSE.
          DATA: lv_fld_tgt_desc TYPE agr_title,
                lv_menu_nrm_chg TYPE abap_bool,
                lv_menu_nrm_sum TYPE string,
                lv_menu_nrm_err TYPE string,
                lv_der_drf_live TYPE abap_bool,
                lv_der_drf_list TYPE string.
          CLEAR: lv_fld_tgt_desc, lv_menu_nrm_chg, lv_menu_nrm_sum,
                 lv_menu_nrm_err, lv_der_drf_live, lv_der_drf_list.

          IF ls_role-role_desc IS NOT INITIAL.
            lv_fld_tgt_desc = ls_role-role_desc.
          ELSE.
            SELECT SINGLE text FROM agr_texts INTO @lv_fld_tgt_desc
              WHERE agr_name = @ls_role-agr_name AND spras = @sy-langu AND line = '00000'.
            IF sy-subrc <> 0 OR lv_fld_tgt_desc IS INITIAL.
              lv_fld_tgt_desc = ls_role-agr_name.
            ENDIF.
          ENDIF.

          IF lt_tcodes_to_add IS INITIAL AND lt_tcodes_to_del IS INITIAL.
            " Always normalize to exactly 1 root folder (= Role Description) & move loose TCodes inside
            PERFORM normalize_single_folder_menu USING    lv_fld_tgt_desc
                                                 CHANGING lt_curr_nodes lt_curr_texts
                                                          lv_menu_nrm_chg lv_menu_nrm_sum.
            IF lv_menu_nrm_chg = abap_true.
              CLEAR: lv_err_flag, lt_bapiret.
              CALL FUNCTION 'PRGN_STRU_SAVE_NODES'
                EXPORTING
                  activity_group    = ls_role-agr_name
                  use_global_tables = space
                  enqueue           = space
                  no_commit         = 'X'
                IMPORTING
                  error_flag        = lv_err_flag
                TABLES
                  menu_hierarchy    = lt_curr_nodes
                  menu_texts        = lt_curr_texts
                  return            = lt_bapiret
                EXCEPTIONS
                  not_authorized          = 1
                  activity_group_enqueued = 2
                  OTHERS                  = 3.
              lv_rc = sy-subrc.
              IF lv_rc = 0 AND lv_err_flag IS INITIAL.
                CALL FUNCTION 'PRGN_SET_MENU_TIMESTAMP'
                  EXPORTING
                    activity_group = ls_role-agr_name
                    no_commit      = 'X'
                  EXCEPTIONS
                    OTHERS         = 0.
                COMMIT WORK AND WAIT.
              ELSE.
                ROLLBACK WORK.
                CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
                PERFORM format_bapi_message USING lt_bapiret CHANGING lv_menu_nrm_err.
                IF lv_menu_nrm_err IS INITIAL.
                  lv_menu_nrm_err = |Failed to save normalized menu (error_flag={ lv_err_flag }, rc={ lv_rc }).|.
                ENDIF.
              ENDIF.
            ENDIF.

            CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
              EXPORTING
                activity_group = ls_role-agr_name
              EXCEPTIONS
                OTHERS         = 0.
            IF lv_menu_nrm_err IS NOT INITIAL.
              ls_res-status  = gc_status_err.
              ls_res-action  = 'ERROR'.
              ls_res-message = lv_menu_nrm_err.
            ELSEIF lv_desc_changed = abap_true.
              PERFORM set_role_description USING ls_role-agr_name ls_role-role_desc abap_true
                                           CHANGING lv_desc_warn.
              IF lv_desc_warn IS NOT INITIAL AND lv_desc_warn NP '[W]*'.
                ls_res-status  = gc_status_err.
                ls_res-action  = 'ERROR'.
                ls_res-message = |Failed to update role description: { lv_desc_warn }|.
              ELSE.
                " PRGN_RFC_CHANGE_TEXTS already updates AGR_DEFINE timestamp and commits under its own lock
                ls_res-status  = COND #( WHEN lv_desc_warn IS NOT INITIAL THEN gc_status_warn ELSE gc_status_ok ).
                ls_res-action  = 'UPDATED'.
                ls_res-message = |Updated role description (kept { lines( lt_tcodes_to_keep ) } valid TCodes).|.
                IF lv_menu_nrm_chg = abap_true.
                  ls_res-message = |{ ls_res-message } Menu: { lv_menu_nrm_sum }.|.
                ENDIF.
                IF lv_desc_warn IS NOT INITIAL.
                  ls_res-message = |{ ls_res-message } Description warning: { lv_desc_warn }|.
                ENDIF.
              ENDIF.
            ELSEIF lv_menu_nrm_chg = abap_true.
              ls_res-status  = gc_status_ok.
              ls_res-action  = 'UPDATED'.
              ls_res-message = |TCodes matched ({ lines( lt_tcodes_to_keep ) } valid). Menu: { lv_menu_nrm_sum }.|.
            ELSE.
              ls_res-status  = gc_status_ok.
              ls_res-action  = 'UP-TO-DATE'.
              ls_res-message = |Role menu up-to-date. All { lines( lt_tcodes_to_keep ) } valid TCodes already match exactly. No changes needed.|.
            ENDIF.
            IF ls_res-status <> gc_status_err AND p_genprf = abap_true.
              DATA: lv_cb_col   TYPE char10,
                    lv_cb_msg   TYPE char200,
                    lv_cb_act   TYPE char01,
                    lv_cb_noa   TYPE char01,
                    lv_cb_rc    TYPE sy-subrc,
                    lv_cb_drift TYPE abap_bool.
              CLEAR: lv_cb_col, lv_cb_msg, lv_cb_act, lv_cb_noa, lv_cb_drift, lv_gen_err.
              CALL FUNCTION 'PRGN_CHECK_PROFILE_STATUS'
                EXPORTING
                  activity_group        = ls_role-agr_name
                IMPORTING
                  message_text          = lv_cb_msg
                  recommended_action    = lv_cb_act
                  led_color             = lv_cb_col
                  no_authorization_data = lv_cb_noa
                EXCEPTIONS
                  OTHERS                = 1.
              lv_cb_rc = sy-subrc.
              PERFORM check_master_org_drift USING ls_role-agr_name CHANGING lv_cb_drift.
              IF ( ( lv_cb_rc = 0 AND lv_cb_col <> 'GREEN' ) OR lv_cb_drift = abap_true )
                 AND NOT ( lt_tcodes_to_keep IS INITIAL AND lv_cb_noa = 'X' ).
                DATA(lv_cb_reb) = xsdbool( lv_cb_rc = 0 AND ( lv_cb_act = 'M' OR lv_cb_act = 'N'
                                                              OR lv_cb_noa = 'X' OR lv_cb_col = 'RED' ) ).
                PERFORM generate_master_role_profile USING ls_role-agr_name lv_cb_reb abap_true CHANGING lv_gen_err.
                CLEAR: lv_adj_err_cnt, lv_der_cnt_skp, lv_adj_roles, lv_adj_sum.
                IF p_adjder = abap_true AND lv_gen_err IS INITIAL.
                  PERFORM adjust_derived_roles USING ls_role-agr_name CHANGING lv_adj_roles lv_adj_sum lv_adj_err_cnt.
                  ls_res-derived_roles = lv_adj_roles.
                ELSEIF p_adjder = abap_true.
                  SELECT COUNT(*) FROM agr_define INTO @lv_der_cnt_skp
                    WHERE parent_agr = @ls_role-agr_name.
                ENDIF.
                ls_res-action = 'UPDATED'.
                IF lv_gen_err IS NOT INITIAL.
                  ls_res-status  = gc_status_warn.
                  ls_res-message = |Menu matched ({ lines( lt_tcodes_to_keep ) } TCodes). Profile/Org warning: { lv_gen_err }|.
                ELSEIF lv_adj_err_cnt > 0 OR lv_der_cnt_skp > 0.
                  ls_res-status  = gc_status_warn.
                  ls_res-message = |Menu matched ({ lines( lt_tcodes_to_keep ) } TCodes); Master profile compiled to GREEN{ COND string( WHEN p_star = abap_true THEN ` (all open auths filled with '*')` ELSE `` ) }.|.
                ELSE.
                  ls_res-status  = gc_status_ok.
                  ls_res-message = |Menu matched ({ lines( lt_tcodes_to_keep ) } TCodes); Master profile compiled to GREEN{ COND string( WHEN p_star = abap_true THEN ` (all open auths filled with '*')` ELSE `` ) }.|.
                ENDIF.
                IF lv_menu_nrm_chg = abap_true.
                  ls_res-message = |Menu: { lv_menu_nrm_sum }. { ls_res-message }|.
                ENDIF.
                IF lv_desc_changed = abap_true.
                  ls_res-message = |Updated role description. { ls_res-message }|.
                ENDIF.
                IF lv_desc_warn IS NOT INITIAL.
                  ls_res-status  = gc_status_warn.
                  ls_res-message = |{ ls_res-message } Description warning: { lv_desc_warn }|.
                ENDIF.
                IF lv_adj_sum IS NOT INITIAL.
                  CONCATENATE ls_res-message lv_adj_sum INTO ls_res-message SEPARATED BY space.
                ENDIF.
                IF lv_der_cnt_skp > 0.
                  ls_res-message = |{ ls_res-message } Skipped adjusting { lv_der_cnt_skp } derived role(s) due to Master profile/org failure.|.
                ENDIF.
              ELSEIF p_adjder = abap_true.
                " Close UP-TO-DATE gap: sync Master -> Derived if child auths/manual objects drifted
                PERFORM check_derived_auth_drift USING    ls_role-agr_name
                                                 CHANGING lv_der_drf_live lv_der_drf_list.
                IF lv_der_drf_live = abap_true.
                  CLEAR: lv_adj_err_cnt, lv_adj_roles, lv_adj_sum.
                  PERFORM adjust_derived_roles USING ls_role-agr_name CHANGING lv_adj_roles lv_adj_sum lv_adj_err_cnt.
                  ls_res-derived_roles = lv_adj_roles.
                  ls_res-action        = 'UPDATED'.
                  IF lv_adj_err_cnt > 0.
                    ls_res-status = gc_status_warn.
                  ENDIF.
                  IF lv_adj_sum IS NOT INITIAL.
                    CONCATENATE ls_res-message lv_adj_sum INTO ls_res-message SEPARATED BY space.
                  ENDIF.
                ENDIF.
              ENDIF.
            ENDIF.
            IF lv_invalid_cnt > 0.
              IF ls_res-status = gc_status_ok.
                ls_res-status = gc_status_warn.
              ENDIF.
              ls_res-message = |Warning: { lv_invalid_cnt } TCode(s) not in TSTC: [{ lv_invalid_list }] (excluded). { ls_res-message }|.
            ENDIF.

          ELSE.
            " Changes exist: Add missing TCodes and/or Remove surplus TCodes!
            IF lt_tcodes_to_del IS NOT INITIAL.
              DATA: lt_node_del_ids TYPE STANDARD TABLE OF menu_num_8.
              CLEAR lt_node_del_ids.
              LOOP AT lt_curr_nodes ASSIGNING FIELD-SYMBOL(<ls_cn_del>).
                CLEAR ls_stck.
                ls_stck = <ls_cn_del>-string1.
                IF ls_stck-reporttype = 'TR'.
                  DATA(lv_tr_del) = CONV tcode( ls_stck-report ).
                  READ TABLE lt_tcodes_to_del WITH KEY table_line = lv_tr_del TRANSPORTING NO FIELDS.
                  IF sy-subrc = 0.
                    APPEND <ls_cn_del>-object_id TO lt_node_del_ids.
                  ENDIF.
                ENDIF.
              ENDLOOP.

              LOOP AT lt_node_del_ids INTO DATA(lv_did).
                DELETE lt_curr_nodes WHERE object_id = lv_did.
                DELETE lt_curr_texts WHERE object_id = lv_did.
              ENDLOOP.
            ENDIF.

            IF lt_tcodes_to_add IS NOT INITIAL.
              DATA: lv_root_sort TYPE menu_num_8.
              CLEAR: lv_target_folder, lv_target_level, lv_has_folder,
                     lv_max_id, lv_max_sort, lv_root_sort.
              lv_max_id = 1.

              LOOP AT lt_curr_nodes ASSIGNING FIELD-SYMBOL(<ls_cn>).
                IF <ls_cn>-object_id > lv_max_id.
                  lv_max_id = <ls_cn>-object_id.
                ENDIF.
                IF <ls_cn>-parent_id = 1 AND <ls_cn>-sort_order > lv_root_sort.
                  lv_root_sort = <ls_cn>-sort_order.
                ENDIF.
              ENDLOOP.

              IF ls_role-role_desc IS NOT INITIAL.
                LOOP AT lt_curr_texts ASSIGNING FIELD-SYMBOL(<ls_ct>) WHERE text = ls_role-role_desc.
                  READ TABLE lt_curr_nodes ASSIGNING <ls_cn>
                    WITH KEY object_id = <ls_ct>-object_id folder = 'X'.
                  IF sy-subrc = 0.
                    lv_target_folder = <ls_cn>-object_id.
                    lv_target_level  = <ls_cn>-menu_level + 1.
                    lv_has_folder    = abap_true.
                    EXIT.
                  ENDIF.
                ENDLOOP.
              ENDIF.

              IF lv_has_folder = abap_false.
                READ TABLE lt_curr_nodes ASSIGNING <ls_cn> WITH KEY folder = 'X'.
                IF sy-subrc = 0.
                  lv_target_folder = <ls_cn>-object_id.
                  lv_target_level  = <ls_cn>-menu_level + 1.
                  lv_has_folder    = abap_true.
                ENDIF.
              ENDIF.

              IF lv_has_folder = abap_true.
                LOOP AT lt_curr_nodes ASSIGNING <ls_cn> WHERE parent_id = lv_target_folder.
                  IF <ls_cn>-sort_order > lv_max_sort.
                    lv_max_sort = <ls_cn>-sort_order.
                  ENDIF.
                ENDLOOP.
              ELSE.
                " Create a real root folder under SAP's implicit virtual root (PARENT_ID=1, OBJECT_ID>=2)
                lv_max_id    = lv_max_id + 1.
                lv_root_sort = lv_root_sort + 10.
                APPEND VALUE agr_shier(
                  object_id  = lv_max_id
                  parent_id  = 1
                  menu_level = 1
                  sort_order = lv_root_sort
                  folder     = 'X'
                ) TO lt_curr_nodes.
                DATA(lv_new_fld_txt) = VALUE agr_shiert(
                  object_id = lv_max_id
                  spras     = sy-langu
                  text      = lv_create_desc
                ).
                APPEND lv_new_fld_txt TO lt_curr_texts.
                IF sy-langu NE 'E'.
                  lv_new_fld_txt-spras = 'E'.
                  APPEND lv_new_fld_txt TO lt_curr_texts.
                ENDIF.
                lv_target_folder = lv_max_id.
                lv_target_level  = 2.
                lv_max_sort      = 0.
              ENDIF.

              LOOP AT lt_tcodes_to_add INTO DATA(ls_add_tc).
                lv_max_id   = lv_max_id + 1.
                lv_max_sort = lv_max_sort + 10.

                DATA(ls_new_node) = VALUE agr_shier(
                  object_id  = lv_max_id
                  parent_id  = lv_target_folder
                  menu_level = lv_target_level
                  sort_order = lv_max_sort
                ).
                CLEAR ls_stck.
                ls_stck-reporttype  = 'TR'.
                ls_stck-report      = ls_add_tc-tcode.
                ls_new_node-string1 = ls_stck.
                APPEND ls_new_node TO lt_curr_nodes.

                DATA(ls_new_txt) = VALUE agr_shiert(
                  object_id = lv_max_id
                  spras     = sy-langu
                  text      = ls_add_tc-ttext
                ).
                APPEND ls_new_txt TO lt_curr_texts.

                IF sy-langu NE 'E'.
                  ls_new_txt-spras = 'E'.
                  APPEND ls_new_txt TO lt_curr_texts.
                ENDIF.
              ENDLOOP.
            ENDIF.

            " C. Normalize to 1 root folder (= Role Description) & move all loose TCodes inside BEFORE saving
            PERFORM normalize_single_folder_menu USING    lv_fld_tgt_desc
                                                 CHANGING lt_curr_nodes lt_curr_texts
                                                          lv_menu_nrm_chg lv_menu_nrm_sum.

            " Save modified menu nodes while holding continuous lock (enqueue = space, no_commit = 'X')
            CLEAR: lv_err_flag, lt_bapiret.
            CALL FUNCTION 'PRGN_STRU_SAVE_NODES'
              EXPORTING
                activity_group    = ls_role-agr_name
                use_global_tables = space
                enqueue           = space
                no_commit         = 'X'
              IMPORTING
                error_flag        = lv_err_flag
              TABLES
                menu_hierarchy    = lt_curr_nodes
                menu_texts        = lt_curr_texts
                return            = lt_bapiret
              EXCEPTIONS
                not_authorized          = 1
                activity_group_enqueued = 2
                OTHERS                  = 3.
            lv_rc = sy-subrc.

            " Persist the menu change while still holding the role lock, BEFORE dequeue and profile
            " generation: generate_master_role_profile / set_org_levels_default issue ROLLBACK WORK on
            " failure, which would otherwise silently discard the uncommitted menu save.
            IF lv_rc = 0 AND lv_err_flag IS INITIAL.
              CALL FUNCTION 'PRGN_SET_MENU_TIMESTAMP'
                EXPORTING
                  activity_group = ls_role-agr_name
                  no_commit      = 'X'
                EXCEPTIONS
                  OTHERS         = 0.
              COMMIT WORK AND WAIT.
            ENDIF.

            CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
              EXPORTING
                activity_group = ls_role-agr_name
              EXCEPTIONS
                OTHERS         = 0.

            IF lv_rc = 0 AND lv_err_flag IS INITIAL.
              " Rebuild auth data while strictly preserving already-maintained AGR_1252 orgs
              IF p_genprf = abap_true.
                PERFORM generate_master_role_profile USING ls_role-agr_name abap_true abap_true CHANGING lv_gen_err.
              ELSE.
                PERFORM set_org_levels_default USING ls_role-agr_name abap_false abap_true CHANGING lv_gen_err.
              ENDIF.

              IF lv_desc_changed = abap_true.
                PERFORM set_role_description USING ls_role-agr_name ls_role-role_desc abap_true
                                             CHANGING lv_desc_warn.
              ENDIF.
              COMMIT WORK AND WAIT.

              CLEAR: lv_adj_err_cnt, lv_der_cnt_skp.
              IF p_adjder = abap_true AND p_genprf = abap_true AND lv_gen_err IS INITIAL.
                PERFORM adjust_derived_roles USING ls_role-agr_name CHANGING lv_adj_roles lv_adj_sum lv_adj_err_cnt.
                ls_res-derived_roles = lv_adj_roles.
              ELSEIF p_adjder = abap_true.
                SELECT COUNT(*) FROM agr_define INTO @lv_der_cnt_skp
                  WHERE parent_agr = @ls_role-agr_name.
              ENDIF.

              ls_res-status  = COND #( WHEN lv_adj_err_cnt > 0 OR lv_gen_err IS NOT INITIAL
                                            OR lv_desc_warn IS NOT INITIAL OR lv_der_cnt_skp > 0
                                       THEN gc_status_warn ELSE gc_status_ok ).
              ls_res-action  = 'UPDATED'.
              IF lv_gen_err IS INITIAL.
                DATA(lv_cb_olbl) = COND string( WHEN p_orgdef = abap_true THEN `'-1'` ELSE `'*'` ).
                ls_res-message = |Synchronized menu: Added { lines( lt_tcodes_to_add ) } [{ lv_str_add }], Removed { lines( lt_tcodes_to_del ) } [{ lv_str_del }], Kept { lines( lt_tcodes_to_keep ) }; Master orgs set to { lv_cb_olbl }.|.
              ELSE.
                ls_res-message = |Synchronized menu: Added { lines( lt_tcodes_to_add ) } [{ lv_str_add }], Removed { lines( lt_tcodes_to_del ) } [{ lv_str_del }], Kept { lines( lt_tcodes_to_keep ) }. Profile/Org warning: { lv_gen_err }|.
              ENDIF.
              IF lv_menu_nrm_chg = abap_true.
                ls_res-message = |{ ls_res-message } Menu: { lv_menu_nrm_sum }.|.
              ENDIF.
              IF lv_desc_warn IS NOT INITIAL.
                ls_res-message = |{ ls_res-message } Description warning: { lv_desc_warn }|.
              ENDIF.
              IF lv_adj_sum IS NOT INITIAL.
                CONCATENATE ls_res-message lv_adj_sum INTO ls_res-message SEPARATED BY space.
              ENDIF.
              IF lv_der_cnt_skp > 0 AND p_genprf = abap_true.
                ls_res-message = |{ ls_res-message } Skipped adjusting { lv_der_cnt_skp } derived role(s) due to Master profile/org failure.|.
              ELSEIF lv_der_cnt_skp > 0.
                ls_res-message = |{ ls_res-message } Skipped adjusting { lv_der_cnt_skp } derived role(s): requires Auto-Generate Auth Profiles = 'X' before derivation.|.
              ENDIF.
              IF lv_invalid_cnt > 0.
                ls_res-status  = gc_status_warn.
                ls_res-message = |Warning: { lv_invalid_cnt } TCode(s) not in TSTC: [{ lv_invalid_list }] (excluded). { ls_res-message }|.
              ENDIF.
            ELSE.
              ROLLBACK WORK.
              CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
              ls_res-status  = gc_status_err.
              ls_res-action  = 'ERROR'.
              PERFORM format_bapi_message USING lt_bapiret CHANGING ls_res-message.
              IF ls_res-message IS INITIAL.
                ls_res-message = |Failed to save updated role menu (error_flag = { lv_err_flag }, sy-subrc = { lv_rc }).|.
              ENDIF.
            ENDIF.
          ENDIF.
        ENDIF.
      ENDIF.
    ENDIF.

    " Retrieve generated profile name from AGR_1016
    SELECT SINGLE profile FROM agr_1016 INTO ls_res-profile
      WHERE agr_name = ls_role-agr_name.

    APPEND ls_res TO gt_results.
  ENDLOOP.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form format_bapi_message
*&---------------------------------------------------------------------*
FORM format_bapi_message USING    it_bapiret TYPE bapiret2_t
                         CHANGING cv_msg     TYPE string.
  DATA lv_txt TYPE string.
  CLEAR cv_msg.
  LOOP AT it_bapiret INTO DATA(ls_bapi) WHERE type CA 'EAX'.
    lv_txt = ls_bapi-message.
    IF lv_txt IS INITIAL AND ls_bapi-id IS NOT INITIAL.
      MESSAGE ID ls_bapi-id TYPE 'S' NUMBER ls_bapi-number
        WITH ls_bapi-message_v1 ls_bapi-message_v2 ls_bapi-message_v3 ls_bapi-message_v4
        INTO lv_txt.
    ENDIF.
    IF lv_txt IS INITIAL.
      lv_txt = |BAPI { ls_bapi-type } ({ ls_bapi-id }/{ ls_bapi-number })|.
    ENDIF.
    IF cv_msg IS INITIAL.
      cv_msg = lv_txt.
    ELSE.
      CONCATENATE cv_msg '|' lv_txt INTO cv_msg SEPARATED BY space.
    ENDIF.
  ENDLOOP.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form check_master_org_drift
*&---------------------------------------------------------------------*
FORM check_master_org_drift USING    iv_agr_name TYPE agr_name
                            CHANGING ev_drift    TYPE abap_bool.
  DATA: lt_1252_d TYPE STANDARD TABLE OF agr_1252,
        lt_1251_v TYPE STANDARD TABLE OF agval,
        lv_tgt    TYPE agval.

  ev_drift = abap_false.
  lv_tgt   = COND agval( WHEN p_orgdef = abap_true THEN '-1' ELSE '*' ).

  SELECT varbl, low, high FROM agr_1252 INTO CORRESPONDING FIELDS OF TABLE @lt_1252_d
    WHERE agr_name = @iv_agr_name.

  LOOP AT lt_1252_d INTO DATA(ls_d).
    IF p_orgdef = abap_false
       AND ( ls_d-varbl = '$RFC_SYSID' OR ls_d-varbl = '$RFC_CLIENT' OR ls_d-varbl = '$RFC_USER' ).
      CONTINUE.
    ENDIF.
    IF ls_d-low <> lv_tgt OR ls_d-high IS NOT INITIAL.
      ev_drift = abap_true.
      RETURN.
    ENDIF.
  ENDLOOP.

  SELECT DISTINCT f~low FROM agr_1251 AS f
    INNER JOIN agr_1250 AS h
      ON  h~agr_name = f~agr_name
      AND h~object   = f~object
      AND h~auth     = f~auth
    INTO TABLE @lt_1251_v
    WHERE f~agr_name = @iv_agr_name AND f~low LIKE '$%'
      AND f~deleted  = @space AND f~copied <> 'I'
      AND h~deleted  = @space AND h~copied <> 'I'.
  LOOP AT lt_1251_v INTO DATA(lv_v).
    IF line_exists( gt_usorg_map[ KEY by_varbl COMPONENTS varbl = lv_v ] ).
      READ TABLE lt_1252_d WITH KEY varbl = lv_v TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        ev_drift = abap_true.
        RETURN.
      ENDIF.
    ENDIF.
  ENDLOOP.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form set_org_levels_default
*&---------------------------------------------------------------------*
* Sets Master Role AGR_1252 org levels per p_orgdef:
*   p_orgdef = 'X' -> '-1' for all Master org levels (standard Master hygiene)
*   p_orgdef = ' ' -> '*' for all non-RFC Master org levels (with S_USER_VAL check)
*&---------------------------------------------------------------------*
FORM set_org_levels_default USING    iv_agr_name       TYPE agr_name
                                     iv_already_enq    TYPE abap_bool
                                     iv_preserve_maint TYPE abap_bool
                            CHANGING ev_err            TYPE string.
  DATA: lt_org_levels TYPE TABLE OF pt1252,
        lt_norm_orgs  TYPE TABLE OF pt1252,
        lt_seen_vars  TYPE HASHED TABLE OF agval WITH UNIQUE KEY table_line,
        lv_org_mod    TYPE abap_bool,
        lv_target_val TYPE agval,
        lv_org_fld    TYPE xuvariable.

  CLEAR: lt_org_levels, lt_norm_orgs, lt_seen_vars, lv_org_mod, ev_err.
  lv_target_val = COND agval( WHEN p_orgdef = abap_true THEN '-1' ELSE '*' ).

  IF iv_already_enq = abap_false.
    CALL FUNCTION 'PRGN_ACTIVITY_GROUP_ENQUEUE'
      EXPORTING
        activity_group = iv_agr_name
        chk_setting    = space
        no_dialog      = 'X'
      EXCEPTIONS
        foreign_lock            = 1
        system_error            = 2
        transport_check_problem = 3
        OTHERS                  = 4.
    IF sy-subrc <> 0.
      ev_err = |Role '{ iv_agr_name }' is locked or cannot be enqueued for org defaults (rc={ sy-subrc }).|.
      RETURN.
    ENDIF.
  ENDIF.

  CALL FUNCTION 'PRGN_CLEAR_BUFFER'.

  CALL FUNCTION 'PRGN_1252_READ_ORG_LEVELS'
    EXPORTING
      activity_group    = iv_agr_name
    TABLES
      org_levels        = lt_org_levels
    EXCEPTIONS
      no_data_available = 1
      OTHERS            = 2.
  IF sy-subrc = 2.
    ev_err = |PRGN_1252_READ_ORG_LEVELS failed for '{ iv_agr_name }' (rc=2).|.
    IF iv_already_enq = abap_false.
      CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
        EXPORTING
          activity_group = iv_agr_name
        EXCEPTIONS
          OTHERS         = 0.
    ENDIF.
    RETURN.
  ENDIF.

  " Collect all active $VARBL from AGR_1251 missing in AGR_1252
  DATA: lt_auth_vars TYPE TABLE OF agval.
  SELECT DISTINCT f~low FROM agr_1251 AS f
    INNER JOIN agr_1250 AS h
      ON  h~agr_name = f~agr_name
      AND h~object   = f~object
      AND h~auth     = f~auth
    INTO TABLE @lt_auth_vars
    WHERE f~agr_name = @iv_agr_name AND f~low LIKE '$%'
      AND f~deleted  = @space AND f~copied <> 'I'
      AND h~deleted  = @space AND h~copied <> 'I'.
  LOOP AT lt_auth_vars INTO DATA(lv_var).
    IF line_exists( gt_usorg_map[ KEY by_varbl COMPONENTS varbl = lv_var ] ).
      READ TABLE lt_org_levels WITH KEY varbl = lv_var TRANSPORTING NO FIELDS.
      IF sy-subrc <> 0.
        APPEND VALUE pt1252( varbl = lv_var low = space high = space ) TO lt_org_levels.
        lv_org_mod = abap_true.
      ENDIF.
    ENDIF.
  ENDLOOP.

  " Normalize every Master org variable according to p_orgdef ('-1' when checked, '*' when unchecked)
  " Preserve existing non-wildcard $RFC_* values when p_orgdef = abap_false so profile generation stays valid
  LOOP AT lt_org_levels INTO DATA(ls_org).
    IF ls_org-varbl = '$RFC_SYSID' OR ls_org-varbl = '$RFC_CLIENT' OR ls_org-varbl = '$RFC_USER'.
      IF p_orgdef = abap_false
         AND ( ( ls_org-low IS NOT INITIAL AND ls_org-low <> '*' AND ls_org-low <> '$' )
               OR ls_org-high IS NOT INITIAL ).
        APPEND ls_org TO lt_norm_orgs.
        INSERT ls_org-varbl INTO TABLE lt_seen_vars.
        CONTINUE.
      ENDIF.
    ENDIF.

    IF line_exists( lt_seen_vars[ table_line = ls_org-varbl ] ).
      lv_org_mod = abap_true.
      CONTINUE.
    ENDIF.
    INSERT ls_org-varbl INTO TABLE lt_seen_vars.

    DATA(lv_eff_val) = lv_target_val.
    IF p_orgdef = abap_false.
      IF ls_org-varbl = '$RFC_SYSID' OR ls_org-varbl = '$RFC_CLIENT' OR ls_org-varbl = '$RFC_USER'.
        lv_eff_val = space.
      ELSE.
        " SAP PFCG (SUPRN_CHECK_S_USER_VAL) checks $ORGVALUE$ against VARBL+1 (strip leading '$')
        lv_org_fld = COND xuvariable(
          WHEN strlen( ls_org-varbl ) > 1 AND ls_org-varbl(1) = '$' THEN ls_org-varbl+1
          ELSE ls_org-varbl ).
        AUTHORITY-CHECK OBJECT 'S_USER_VAL'
          ID 'OBJECT'     FIELD '$ORGVALUE$'
          ID 'AUTH_FIELD' FIELD lv_org_fld
          ID 'AUTH_VALUE' FIELD '*'.
        IF sy-subrc <> 0.
          ev_err = |No S_USER_VAL '*' for $ORGVALUE$/{ lv_org_fld } ({ ls_org-varbl }).|.
          EXIT.
        ENDIF.
      ENDIF.
    ENDIF.

    IF ls_org-low <> lv_eff_val OR ls_org-high IS NOT INITIAL.
      ls_org-low  = lv_eff_val.
      ls_org-high = space.
      lv_org_mod  = abap_true.
    ENDIF.
    APPEND ls_org TO lt_norm_orgs.
  ENDLOOP.

  IF ev_err IS INITIAL AND lv_org_mod = abap_true AND lt_norm_orgs IS NOT INITIAL.
    lt_org_levels = lt_norm_orgs.
    SORT lt_org_levels BY varbl low high.
    DELETE ADJACENT DUPLICATES FROM lt_org_levels COMPARING varbl low high.

    CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
    CALL FUNCTION 'PRGN_1252_SAVE_ORG_LEVELS'
      EXPORTING
        activity_group = iv_agr_name
      TABLES
        org_levels     = lt_org_levels
      EXCEPTIONS
        OTHERS         = 1.
    IF sy-subrc <> 0.
      ev_err = |PRGN_1252_SAVE_ORG_LEVELS failed for '{ iv_agr_name }' (rc={ sy-subrc }).|.
    ENDIF.

    IF ev_err IS INITIAL.
      CALL FUNCTION 'PRGN_SET_ACTGROUP_TIMESTAMP'
        EXPORTING
          activity_group = iv_agr_name
          no_commit      = 'X'
        EXCEPTIONS
          OTHERS         = 0.
      CALL FUNCTION 'PRGN_UPDATE_DATABASE'
        EXCEPTIONS
          OTHERS = 1.
      IF sy-subrc <> 0.
        ev_err = |PRGN_UPDATE_DATABASE failed for '{ iv_agr_name }' (rc={ sy-subrc }).|.
      ENDIF.
    ENDIF.

    IF ev_err IS INITIAL.
      COMMIT WORK AND WAIT.
    ELSE.
      ROLLBACK WORK.
      CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
    ENDIF.
  ENDIF.

  IF iv_already_enq = abap_false.
    CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
      EXPORTING
        activity_group = iv_agr_name
      EXCEPTIONS
        OTHERS         = 0.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form generate_master_role_profile
*&---------------------------------------------------------------------*
* Generates authorization runtime profile for Master Role cleanly:
* 1. Merges menu changes ('M') without wiping existing restrictions
* 2. Locks continuously across 1251 $VARBL bind & 1252 '-1' defaults
* 3. Compiles runtime profile via SUPRN_DARK_MANIPULATE_PROFILE
* 4. Synchronizes role timestamp & commits ONLY when Step 3 succeeds
*&---------------------------------------------------------------------*
FORM generate_master_role_profile USING    iv_agr_name     TYPE agr_name
                                           iv_rebuild_auth TYPE abap_bool
                                           iv_is_existing  TYPE abap_bool
                                  CHANGING ev_err          TYPE string.
  DATA: lt_bapi    TYPE bapiret2_t,
        lv_sub_err TYPE string,
        lv_rc      TYPE sy-subrc.

  CLEAR ev_err.

  " Step 1: Merge menu changes ('M' preserves custom restrictions; NEVER 'X' full wipe)
  " Hold explicit enqueue lock across SUPRN_DARK_MANIPULATE_PROFILE (matches PRGN_AUTO_GENERATE_PROFILE_NEW)
  IF iv_rebuild_auth = abap_true.
    CALL FUNCTION 'PRGN_ACTIVITY_GROUP_ENQUEUE'
      EXPORTING
        activity_group = iv_agr_name
        chk_setting    = space
        no_dialog      = 'X'
      EXCEPTIONS
        foreign_lock            = 1
        system_error            = 2
        transport_check_problem = 3
        OTHERS                  = 4.
    IF sy-subrc <> 0.
      ev_err = |Role '{ iv_agr_name }' is locked before auth merge (rc={ sy-subrc }).|.
      RETURN.
    ENDIF.

    " Use SAP SUPRN_AUTH_DATA_IN_EXP_MODE( expert_mode = 'M' ) instead of SUPRN_DARK_MANIPULATE_PROFILE
    " for SU24 merge: SAP LSUPRNF25 FORM check_state_save leaves old d_au_fld rows in global t_au_fld[]
    " whenever an existing Standard object widens, causing SUPRN_DARK_MANIPULATE_PROFILE to raise a
    " false no_auth_for_auth_maint (rc=6) even for SAP_ALL users!
    DATA: lt_exp_1250 TYPE TABLE OF pt1250,
          lt_exp_1251 TYPE TABLE OF pt1251,
          lt_exp_1252 TYPE TABLE OF pt1252,
          lv_mrg_err  TYPE abap_bool.
    CLEAR: lt_bapi, lv_sub_err, lt_exp_1250, lt_exp_1251, lt_exp_1252, lv_mrg_err.

    CALL FUNCTION 'SUPRN_AUTH_DATA_IN_EXP_MODE'
      EXPORTING
        role                = iv_agr_name
        expert_mode         = 'M'
        simulate            = 'X'
        output_in_db_format = 'X'
      TABLES
        auths               = lt_exp_1250
        auth_values         = lt_exp_1251
        org_values          = lt_exp_1252
        return              = lt_bapi
      EXCEPTIONS
        OTHERS              = 1.
    lv_rc = sy-subrc.
    PERFORM format_bapi_message USING lt_bapi CHANGING lv_sub_err.
    IF ( lv_rc <> 0 OR ( lt_exp_1250 IS INITIAL AND lt_bapi IS NOT INITIAL ) ) AND lv_sub_err IS INITIAL.
      lv_sub_err = |Auth merge failed (sy-subrc = { lv_rc })|.
    ENDIF.

    IF lv_sub_err IS INITIAL.
      " Match SAP LSUPRNF43 db_save_auth normalization (clear copied/neu on 1251; neu='O' on 1250)
      LOOP AT lt_exp_1251 ASSIGNING FIELD-SYMBOL(<ls_e51>).
        <ls_e51>-copied = space.
        <ls_e51>-neu    = 'O'.
      ENDLOOP.
      DELETE ADJACENT DUPLICATES FROM lt_exp_1251.
      LOOP AT lt_exp_1250 ASSIGNING FIELD-SYMBOL(<ls_e50>).
        <ls_e50>-neu = 'O'.
      ENDLOOP.

      CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
      CALL FUNCTION 'PRGN_1250_SAVE_AUTH_DATA'
        EXPORTING
          activity_group = iv_agr_name
        TABLES
          auth_data      = lt_exp_1250
        EXCEPTIONS
          OTHERS         = 1.
      IF sy-subrc <> 0.
        lv_mrg_err = abap_true.
      ENDIF.
      IF lv_mrg_err = abap_false.
        CALL FUNCTION 'PRGN_1251_SAVE_FIELD_VALUES'
          EXPORTING
            activity_group = iv_agr_name
          TABLES
            field_values   = lt_exp_1251
          EXCEPTIONS
            OTHERS         = 1.
        IF sy-subrc <> 0.
          lv_mrg_err = abap_true.
        ENDIF.
      ENDIF.
      IF lv_mrg_err = abap_false.
        CALL FUNCTION 'PRGN_1252_SAVE_ORG_LEVELS'
          EXPORTING
            activity_group = iv_agr_name
          TABLES
            org_levels     = lt_exp_1252
          EXCEPTIONS
            OTHERS         = 1.
        IF sy-subrc <> 0.
          lv_mrg_err = abap_true.
        ENDIF.
      ENDIF.
      IF lv_mrg_err = abap_false.
        CALL FUNCTION 'PRGN_SET_ACTGROUP_TIMESTAMP'
          EXPORTING
            activity_group = iv_agr_name
            no_commit      = 'X'
          EXCEPTIONS
            OTHERS         = 0.
        CALL FUNCTION 'PRGN_UPDATE_DATABASE'
          EXCEPTIONS
            OTHERS = 1.
        IF sy-subrc <> 0.
          lv_mrg_err = abap_true.
        ENDIF.
      ENDIF.
      IF lv_mrg_err = abap_true.
        lv_sub_err = 'Failed to save merged SU24 authorization data'.
      ENDIF.
    ENDIF.

    IF lv_sub_err IS INITIAL.
      COMMIT WORK AND WAIT.
    ELSE.
      ROLLBACK WORK.
      CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
    ENDIF.
    CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
      EXPORTING
        activity_group = iv_agr_name
      EXCEPTIONS
        OTHERS         = 0.

    " Always advance AGR_TIME(PROFILE) & clear FORCE_MIX after a successful merge (even when 0-diff
    " caused PRGN_UPDATE_DATABASE to skip PRGN_SET_PROFILE_TIMESTAMP), under a fresh lock boundary
    IF lv_sub_err IS INITIAL.
      CALL FUNCTION 'PRGN_ACTIVITY_GROUP_ENQUEUE'
        EXPORTING
          activity_group = iv_agr_name
          chk_setting    = space
          no_dialog      = 'X'
        EXCEPTIONS
          OTHERS         = 1.
      IF sy-subrc = 0.
        CALL FUNCTION 'PRGN_SET_PROFILE_TIMESTAMP'
          EXPORTING
            activity_group = iv_agr_name
          EXCEPTIONS
            OTHERS         = 0.
        COMMIT WORK AND WAIT.
        CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
          EXPORTING
            activity_group = iv_agr_name
          EXCEPTIONS
            OTHERS         = 0.
      ENDIF.
    ENDIF.

    IF lv_sub_err IS NOT INITIAL.
      ev_err = lv_sub_err.
      RETURN.
    ENDIF.
  ENDIF.

  " Step 2: Acquire fresh _scope='2' lock per commit boundary (1251 repair -> 1252 defaults)
  " so PRGN_UPDATE_DATABASE's internal COMMIT WORK never drops the lock mid-critical-section
  PERFORM restore_1251_org_bindings USING iv_agr_name abap_false CHANGING lv_sub_err.
  IF lv_sub_err IS INITIAL.
    PERFORM set_org_levels_default USING iv_agr_name abap_false iv_is_existing CHANGING lv_sub_err.
  ENDIF.
  IF lv_sub_err IS NOT INITIAL.
    ev_err = lv_sub_err.
    RETURN.
  ENDIF.

  " Step 3: Compile runtime authorization profile under explicit enqueue lock
  CALL FUNCTION 'PRGN_ACTIVITY_GROUP_ENQUEUE'
    EXPORTING
      activity_group = iv_agr_name
      chk_setting    = space
      no_dialog      = 'X'
    EXCEPTIONS
      foreign_lock            = 1
      system_error            = 2
      transport_check_problem = 3
      OTHERS                  = 4.
  IF sy-subrc <> 0.
    ev_err = |Role '{ iv_agr_name }' is locked before profile generation (rc={ sy-subrc }).|.
    RETURN.
  ENDIF.

  CLEAR: lt_bapi, lv_sub_err.
  CALL FUNCTION 'SUPRN_DARK_MANIPULATE_PROFILE'
    EXPORTING
      activity_group        = iv_agr_name
      fill_orgs_with_star   = space
      fill_fields_with_star = p_star
      no_dialog             = 'X'
      rebuild_auth_data     = space
      generate_profile      = 'X'
    IMPORTING
      return                = lt_bapi
    EXCEPTIONS
      open_auths                    = 1
      no_auth_for_gen               = 2
      no_auths                      = 3
      too_many_auths                = 4
      error_when_generating_profile = 5
      no_auth_for_auth_maint        = 6
      no_auth_for_role_change       = 7
      no_auth_for_prof_creation     = 8
      error_message                 = 9
      OTHERS                        = 10.
  lv_rc = sy-subrc.
  PERFORM format_bapi_message USING lt_bapi CHANGING lv_sub_err.
  IF lv_rc <> 0 AND lv_sub_err IS INITIAL.
    IF lv_rc = 9 AND sy-msgid IS NOT INITIAL.
      MESSAGE ID sy-msgid TYPE 'S' NUMBER sy-msgno
        WITH sy-msgv1 sy-msgv2 sy-msgv3 sy-msgv4 INTO lv_sub_err.
    ENDIF.
    IF lv_sub_err IS INITIAL.
      lv_sub_err = SWITCH #( lv_rc
        WHEN 1 THEN 'Open/unmaintained authorizations or org levels'
        WHEN 2 THEN 'Missing profile generation authorization (S_USER_PRO)'
        WHEN 3 THEN 'No authorization data found'
        WHEN 4 THEN 'Too many authorizations for profile'
        WHEN 6 THEN 'Missing authorization to fill open auth values with "*" (S_USER_VAL)'
        WHEN 7 THEN 'Missing role change authorization (S_USER_AGR)'
        WHEN 8 THEN 'Missing profile creation authorization (S_USER_PRO)'
        ELSE |Profile generation failed (sy-subrc = { lv_rc })| ).
    ENDIF.
  ENDIF.

  " Step 4: Commit ONLY when profile generation succeeded cleanly (SUPRN updates timestamp internally)
  IF lv_rc = 0 AND lv_sub_err IS INITIAL.
    COMMIT WORK AND WAIT.
  ELSE.
    ROLLBACK WORK.
    CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
    ev_err = lv_sub_err.
  ENDIF.
  CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
    EXPORTING
      activity_group = iv_agr_name
    EXCEPTIONS
      OTHERS         = 0.

  " Safety net: force '*' on ALL remaining open non-org fields (incl. Manual 'U' & critical fields)
  " skipped by SAP LSUPRNF31 check_critical_flds, then retry profile compile once.
  IF p_star = abap_true AND lv_rc = 1.
    DATA: lv_m_sn_chg TYPE abap_bool,
          lv_m_sn_err TYPE string.
    CLEAR: lv_m_sn_chg, lv_m_sn_err.
    PERFORM fill_all_open_auth_fields USING    iv_agr_name
                                      CHANGING lv_m_sn_chg lv_m_sn_err.
    IF lv_m_sn_chg = abap_true AND lv_m_sn_err IS INITIAL.
      CALL FUNCTION 'PRGN_ACTIVITY_GROUP_ENQUEUE'
        EXPORTING
          activity_group          = iv_agr_name
          chk_setting             = space
          no_dialog               = 'X'
        EXCEPTIONS
          foreign_lock            = 1
          system_error            = 2
          transport_check_problem = 3
          OTHERS                  = 4.
      IF sy-subrc = 0.
        CLEAR: lt_bapi, lv_sub_err.
        CALL FUNCTION 'SUPRN_DARK_MANIPULATE_PROFILE'
          EXPORTING
            activity_group        = iv_agr_name
            fill_orgs_with_star   = space
            fill_fields_with_star = 'X'
            no_dialog             = 'X'
            rebuild_auth_data     = space
            generate_profile      = 'X'
          IMPORTING
            return                = lt_bapi
          EXCEPTIONS
            open_auths                    = 1
            no_auth_for_gen               = 2
            no_auths                      = 3
            too_many_auths                = 4
            error_when_generating_profile = 5
            no_auth_for_auth_maint        = 6
            no_auth_for_role_change       = 7
            no_auth_for_prof_creation     = 8
            error_message                 = 9
            OTHERS                        = 10.
        lv_rc = sy-subrc.
        PERFORM format_bapi_message USING lt_bapi CHANGING lv_sub_err.
        IF lv_rc = 0 AND lv_sub_err IS INITIAL.
          COMMIT WORK AND WAIT.
          CLEAR ev_err.
        ELSE.
          ROLLBACK WORK.
          CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
          IF lv_sub_err IS NOT INITIAL.
            ev_err = lv_sub_err.
          ENDIF.
        ENDIF.
        CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
          EXPORTING
            activity_group = iv_agr_name
          EXCEPTIONS
            OTHERS         = 0.
      ENDIF.
    ELSEIF lv_m_sn_err IS NOT INITIAL.
      ev_err = |{ ev_err }; { lv_m_sn_err }|.
    ENDIF.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form adjust_derived_roles
*&---------------------------------------------------------------------*
* Automatically propagates updated authorization objects from Master Role
* down to all inheriting Derived Roles, strictly preserving their existing
* Org Levels (AGR_1252).
*&---------------------------------------------------------------------*
FORM adjust_derived_roles USING    iv_master_agr  TYPE agr_name
                          CHANGING cv_der_roles   TYPE string
                                   cv_der_summary TYPE string
                                   cv_err_cnt     TYPE i.
  DATA: lt_derived_roles   TYPE STANDARD TABLE OF agr_name,
        lt_child_bapi      TYPE bapiret2_t,
        lt_orig_orgs       TYPE TABLE OF agr_1252,
        lt_cur_child_orgs  TYPE TABLE OF pt1252,
        lt_dist_vars       TYPE STANDARD TABLE OF agval,
        lt_child_vars      TYPE STANDARD TABLE OF agval,
        lt_mast_vars_adj   TYPE STANDARD TABLE OF agval,
        lt_final_child_org TYPE TABLE OF pt1252,
        lv_new_req         TYPE trkorr,
        lv_drv_ok          TYPE char01,
        lv_adj_ok          TYPE char01,
        lv_prf_ok          TYPE char01,
        lv_rc              TYPE sy-subrc,
        lv_succ_cnt        TYPE i,
        lv_err_cnt         TYPE i,
        lv_role_list       TYPE string,
        lv_err_details     TYPE string,
        lv_ch_msg          TYPE string,
        lv_ch_bind_err     TYPE string,
        lv_ch_gen_err      TYPE string,
        lv_ch_gen_rc       TYPE sy-subrc,
        lv_ch_org_auth_err TYPE string,
        lt_orig_man_1250   TYPE ty_t_pt1250,
        lt_orig_man_1251   TYPE ty_t_pt1251,
        lv_rest_man_cnt    TYPE i,
        lv_tot_rest_man    TYPE i,
        lv_man_err         TYPE string.

  CLEAR: cv_der_roles, cv_der_summary, cv_err_cnt, lv_succ_cnt, lv_err_cnt,
         lv_role_list, lv_err_details, lv_tot_rest_man.

  SELECT agr_name FROM agr_define INTO TABLE @lt_derived_roles
    WHERE parent_agr = @iv_master_agr
    ORDER BY agr_name.

  IF lt_derived_roles IS INITIAL.
    RETURN.
  ENDIF.

  SELECT DISTINCT varbl FROM agr_1252 INTO TABLE @lt_mast_vars_adj
    WHERE agr_name = @iv_master_agr.

  LOOP AT lt_derived_roles INTO DATA(lv_child_agr).
    " Per-child authority check
    AUTHORITY-CHECK OBJECT 'S_USER_AGR'
      ID 'ACT_GROUP' FIELD lv_child_agr
      ID 'ACTVT'     FIELD '02'.
    IF sy-subrc <> 0.
      lv_err_cnt = lv_err_cnt + 1.
      IF strlen( lv_err_details ) < 180.
        lv_err_details = COND #( WHEN lv_err_details IS INITIAL
                                 THEN |{ lv_child_agr } (no S_USER_AGR 02)|
                                 ELSE |{ lv_err_details }; { lv_child_agr } (no S_USER_AGR 02)| ).
      ENDIF.
      CONTINUE.
    ENDIF.

    " 1. TOCTOU-safe brief lock to snapshot ALL existing Org Levels of this derived role
    CALL FUNCTION 'PRGN_ACTIVITY_GROUP_ENQUEUE'
      EXPORTING
        activity_group = lv_child_agr
        chk_setting    = space
        no_dialog      = 'X'
      EXCEPTIONS
        foreign_lock            = 1
        system_error            = 2
        transport_check_problem = 3
        OTHERS                  = 4.
    IF sy-subrc <> 0.
      lv_err_cnt = lv_err_cnt + 1.
      IF strlen( lv_err_details ) < 180.
        lv_err_details = COND #( WHEN lv_err_details IS INITIAL
                                 THEN |{ lv_child_agr } (pre-der enqueue rc={ sy-subrc })|
                                 ELSE |{ lv_err_details }; { lv_child_agr } (pre-der enqueue rc={ sy-subrc })| ).
      ENDIF.
      CONTINUE.
    ENDIF.

    CLEAR: lt_orig_orgs, lt_orig_man_1250, lt_orig_man_1251, lv_rest_man_cnt, lv_man_err.
    SELECT * FROM agr_1252 INTO TABLE @lt_orig_orgs
      WHERE agr_name = @lv_child_agr
      ORDER BY counter.

    " Option A / Choice 1: snapshot derived-only manual objects (MODIFIED='U') while locked
    PERFORM snapshot_derived_manual_auths USING    lv_child_agr
                                          CHANGING lt_orig_man_1250 lt_orig_man_1251.

    CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
      EXPORTING
        activity_group = lv_child_agr
      EXCEPTIONS
        OTHERS         = 0.

    " 2. Inherit authorization objects from Master Role via standard FM
    CLEAR: lt_child_bapi, lv_new_req, lv_drv_ok, lv_adj_ok, lv_prf_ok, lv_ch_msg.
    CALL FUNCTION 'PRGN_RFC_CREATE_DERIVATION'
      EXPORTING
        role            = lv_child_agr
        parent_role     = iv_master_agr
        adjust_auths    = 'X'
        profile_gen     = space
        no_dialog       = 'X'
      IMPORTING
        new_request     = lv_new_req
        derivation_ok   = lv_drv_ok
        adjust_auths_ok = lv_adj_ok
        profile_gen_ok  = lv_prf_ok
      TABLES
        return          = lt_child_bapi
      EXCEPTIONS
        error_message   = 98
        OTHERS          = 99.
    lv_rc = sy-subrc.

    DATA(lv_has_der_err) = xsdbool( lv_rc <> 0 OR lv_drv_ok <> 'Y' OR lv_adj_ok <> 'Y' ).
    LOOP AT lt_child_bapi INTO DATA(ls_b_chk) WHERE type CA 'EAX'.
      lv_has_der_err = abap_true.
      EXIT.
    ENDLOOP.

    IF lv_has_der_err = abap_true.
      ROLLBACK WORK.
      CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
      PERFORM format_bapi_message USING lt_child_bapi CHANGING lv_ch_msg.
      IF lv_ch_msg IS INITIAL.
        lv_ch_msg = |derivation error rc={ lv_rc }|.
      ENDIF.
      CLEAR lv_ch_bind_err.
      PERFORM compensate_restore_child_orgs USING lv_child_agr abap_false lt_orig_orgs
                                            CHANGING lv_ch_bind_err.
      IF lv_ch_bind_err IS NOT INITIAL.
        lv_ch_msg = |{ lv_ch_msg }; { lv_ch_bind_err }|.
      ENDIF.
      lv_err_cnt = lv_err_cnt + 1.
      IF strlen( lv_err_details ) < 180.
        lv_err_details = COND #( WHEN lv_err_details IS INITIAL
                                 THEN |{ lv_child_agr } ({ lv_ch_msg })|
                                 ELSE |{ lv_err_details }; { lv_child_agr } ({ lv_ch_msg })| ).
      ENDIF.
      CONTINUE.
    ENDIF.
    COMMIT WORK AND WAIT.

    " 2b. Option A / Choice 1: restore derived-only manual objects (OBJECT absent on Master)
    IF lt_orig_man_1250 IS NOT INITIAL.
      PERFORM restore_derived_manual_auths USING    lv_child_agr
                                                    lt_orig_man_1250
                                                    lt_orig_man_1251
                                           CHANGING lv_rest_man_cnt lv_man_err.
      IF lv_man_err IS NOT INITIAL.
        lv_err_cnt = lv_err_cnt + 1.
        IF strlen( lv_err_details ) < 180.
          lv_err_details = COND #( WHEN lv_err_details IS INITIAL
                                   THEN |{ lv_child_agr } ({ lv_man_err })|
                                   ELSE |{ lv_err_details }; { lv_child_agr } ({ lv_man_err })| ).
        ENDIF.
        CONTINUE.
      ENDIF.
      lv_tot_rest_man = lv_tot_rest_man + lv_rest_man_cnt.
    ENDIF.

    " 3. Repair 1251 $VARBL bindings under its own lock + commit boundary, then acquire a fresh
    "    _scope='2' lock for 1252 read/save so PRGN_UPDATE_DATABASE's commit never drops the lock
    CLEAR: lv_ch_bind_err, lv_ch_gen_err, lv_ch_gen_rc.
    PERFORM restore_1251_org_bindings USING lv_child_agr abap_false CHANGING lv_ch_bind_err.
    IF lv_ch_bind_err IS NOT INITIAL.
      CLEAR lv_ch_msg.
      PERFORM compensate_restore_child_orgs USING lv_child_agr abap_false lt_orig_orgs
                                            CHANGING lv_ch_msg.
      IF lv_ch_msg IS NOT INITIAL.
        lv_ch_bind_err = |{ lv_ch_bind_err }; { lv_ch_msg }|.
      ENDIF.
      lv_err_cnt = lv_err_cnt + 1.
      IF strlen( lv_err_details ) < 180.
        lv_err_details = COND #( WHEN lv_err_details IS INITIAL
                                 THEN |{ lv_child_agr } ({ lv_ch_bind_err })|
                                 ELSE |{ lv_err_details }; { lv_child_agr } ({ lv_ch_bind_err })| ).
      ENDIF.
      CONTINUE.
    ENDIF.

    CALL FUNCTION 'PRGN_ACTIVITY_GROUP_ENQUEUE'
      EXPORTING
        activity_group = lv_child_agr
        chk_setting    = space
        no_dialog      = 'X'
      EXCEPTIONS
        foreign_lock            = 1
        system_error            = 2
        transport_check_problem = 3
        OTHERS                  = 4.
    IF sy-subrc <> 0.
      DATA(lv_enq_post_rc) = sy-subrc.
      CLEAR lv_ch_msg.
      PERFORM compensate_restore_child_orgs USING lv_child_agr abap_false lt_orig_orgs
                                            CHANGING lv_ch_msg.
      lv_err_cnt = lv_err_cnt + 1.
      IF strlen( lv_err_details ) < 180.
        DATA(lv_enq_post_msg) = COND string(
          WHEN lv_ch_msg IS NOT INITIAL THEN |post-der enqueue rc={ lv_enq_post_rc }; { lv_ch_msg }|
          ELSE |post-der enqueue rc={ lv_enq_post_rc }| ).
        lv_err_details = COND #( WHEN lv_err_details IS INITIAL
                                 THEN |{ lv_child_agr } ({ lv_enq_post_msg })|
                                 ELSE |{ lv_err_details }; { lv_child_agr } ({ lv_enq_post_msg })| ).
      ENDIF.
      CONTINUE.
    ENDIF.

    " 4. Restore and preserve ALL multi-value Child Org Levels (AGR_1252), including Master variables
    CLEAR: lt_cur_child_orgs, lt_dist_vars, lt_child_vars, lt_final_child_org.
    CALL FUNCTION 'PRGN_1252_READ_ORG_LEVELS'
      EXPORTING
        activity_group    = lv_child_agr
      TABLES
        org_levels        = lt_cur_child_orgs
      EXCEPTIONS
        no_data_available = 1
        OTHERS            = 2.
    IF sy-subrc = 2.
      CLEAR lv_ch_msg.
      PERFORM compensate_restore_child_orgs USING lv_child_agr abap_true lt_orig_orgs
                                            CHANGING lv_ch_msg.
      CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
        EXPORTING
          activity_group = lv_child_agr
        EXCEPTIONS
          OTHERS         = 0.
      lv_err_cnt = lv_err_cnt + 1.
      IF strlen( lv_err_details ) < 180.
        DATA(lv_rd_err) = COND string( WHEN lv_ch_msg IS NOT INITIAL
                                       THEN |PRGN_1252_READ_ORG_LEVELS rc=2; { lv_ch_msg }|
                                       ELSE `PRGN_1252_READ_ORG_LEVELS rc=2` ).
        lv_err_details = COND #( WHEN lv_err_details IS INITIAL
                                 THEN |{ lv_child_agr } ({ lv_rd_err })|
                                 ELSE |{ lv_err_details }; { lv_child_agr } ({ lv_rd_err })| ).
      ENDIF.
      CONTINUE.
    ENDIF.

    LOOP AT lt_cur_child_orgs INTO DATA(ls_cur_org).
      IF line_exists( gt_usorg_map[ KEY by_varbl COMPONENTS varbl = ls_cur_org-varbl ] ).
        APPEND ls_cur_org-varbl TO lt_dist_vars.
      ENDIF.
    ENDLOOP.
    SELECT DISTINCT f~low FROM agr_1251 AS f
      INNER JOIN agr_1250 AS h
        ON  h~agr_name = f~agr_name
        AND h~object   = f~object
        AND h~auth     = f~auth
      INTO TABLE @lt_child_vars
      WHERE f~agr_name = @lv_child_agr AND f~low LIKE '$%'
        AND f~deleted  = @space AND f~copied <> 'I'
        AND h~deleted  = @space AND h~copied <> 'I'.
    LOOP AT lt_child_vars INTO DATA(lv_ch_v).
      IF line_exists( gt_usorg_map[ KEY by_varbl COMPONENTS varbl = lv_ch_v ] ).
        APPEND lv_ch_v TO lt_dist_vars.
      ENDIF.
    ENDLOOP.
    LOOP AT lt_mast_vars_adj INTO DATA(lv_m_v).
      IF line_exists( gt_usorg_map[ KEY by_varbl COMPONENTS varbl = lv_m_v ] ).
        APPEND lv_m_v TO lt_dist_vars.
      ENDIF.
    ENDLOOP.
    SORT lt_dist_vars.
    DELETE ADJACENT DUPLICATES FROM lt_dist_vars.
    DELETE lt_dist_vars WHERE table_line IS INITIAL.

    CLEAR lv_ch_org_auth_err.
    LOOP AT lt_dist_vars INTO DATA(lv_cvar).
      DATA(lv_found_orig) = abap_false.
      LOOP AT lt_orig_orgs INTO DATA(ls_orig) WHERE varbl = lv_cvar.
        IF ( ls_orig-low IS NOT INITIAL AND ls_orig-low <> '-1' AND ls_orig-low <> '$' )
           OR ls_orig-high IS NOT INITIAL
           OR ( p_orgdef = abap_true AND ls_orig-low = '-1' AND ls_orig-high IS INITIAL ).
          lv_found_orig = abap_true.
          APPEND VALUE pt1252(
            varbl = ls_orig-varbl
            low   = ls_orig-low
            high  = ls_orig-high
          ) TO lt_final_child_org.
        ENDIF.
      ENDLOOP.

      IF lv_found_orig = abap_false.
        IF p_orgdef = abap_true.
          " Respect p_orgdef ('-1') so unmaintained or newly added child orgs are NEVER silently widened to '*'
          APPEND VALUE pt1252( varbl = lv_cvar low = '-1' high = space ) TO lt_final_child_org.
        ELSEIF p_star = abap_true.
          IF lv_cvar = '$RFC_SYSID' OR lv_cvar = '$RFC_CLIENT' OR lv_cvar = '$RFC_USER'.
            APPEND VALUE pt1252( varbl = lv_cvar low = space high = space ) TO lt_final_child_org.
          ELSE.
            " SAP PFCG (SUPRN_CHECK_S_USER_VAL) checks $ORGVALUE$ against VARBL+1 (strip leading '$')
            DATA(lv_ch_org_fld) = COND xuvariable(
              WHEN strlen( lv_cvar ) > 1 AND lv_cvar(1) = '$' THEN lv_cvar+1
              ELSE lv_cvar ).
            AUTHORITY-CHECK OBJECT 'S_USER_VAL'
              ID 'OBJECT'     FIELD '$ORGVALUE$'
              ID 'AUTH_FIELD' FIELD lv_ch_org_fld
              ID 'AUTH_VALUE' FIELD '*'.
            IF sy-subrc <> 0.
              lv_ch_org_auth_err = |No S_USER_VAL '*' for $ORGVALUE$/{ lv_ch_org_fld } ({ lv_cvar })|.
              EXIT.
            ENDIF.
            APPEND VALUE pt1252( varbl = lv_cvar low = '*' high = space ) TO lt_final_child_org.
          ENDIF.
        ELSE.
          APPEND VALUE pt1252( varbl = lv_cvar low = space high = space ) TO lt_final_child_org.
        ENDIF.
      ENDIF.
    ENDLOOP.

    IF lv_ch_org_auth_err IS NOT INITIAL.
      CLEAR lv_ch_msg.
      PERFORM compensate_restore_child_orgs USING lv_child_agr abap_true lt_orig_orgs
                                            CHANGING lv_ch_msg.
      IF lv_ch_msg IS NOT INITIAL.
        lv_ch_org_auth_err = |{ lv_ch_org_auth_err }; { lv_ch_msg }|.
      ENDIF.
      CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
        EXPORTING
          activity_group = lv_child_agr
        EXCEPTIONS
          OTHERS         = 0.
      lv_err_cnt = lv_err_cnt + 1.
      IF strlen( lv_err_details ) < 180.
        lv_err_details = COND #( WHEN lv_err_details IS INITIAL
                                 THEN |{ lv_child_agr } ({ lv_ch_org_auth_err })|
                                 ELSE |{ lv_err_details }; { lv_child_agr } ({ lv_ch_org_auth_err })| ).
      ENDIF.
      CONTINUE.
    ENDIF.

    SORT lt_final_child_org BY varbl low high.
    DELETE ADJACENT DUPLICATES FROM lt_final_child_org COMPARING varbl low high.

    IF lt_final_child_org IS NOT INITIAL.
      CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
      CALL FUNCTION 'PRGN_1252_SAVE_ORG_LEVELS'
        EXPORTING
          activity_group = lv_child_agr
        TABLES
          org_levels     = lt_final_child_org
        EXCEPTIONS
          OTHERS         = 1.
      IF sy-subrc = 0.
        CALL FUNCTION 'PRGN_SET_ACTGROUP_TIMESTAMP'
          EXPORTING
            activity_group = lv_child_agr
            no_commit      = 'X'
          EXCEPTIONS
            OTHERS         = 0.
        CALL FUNCTION 'PRGN_UPDATE_DATABASE'
          EXCEPTIONS
            OTHERS = 1.
        IF sy-subrc = 0.
          COMMIT WORK AND WAIT.
        ELSE.
          ROLLBACK WORK.
          CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
          " Clear gt_roles_enqd cache after ROLLBACK drops _scope = '2' lock, then re-lock inside compensation
          CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
            EXPORTING
              activity_group = lv_child_agr
            EXCEPTIONS
              OTHERS         = 0.
          CLEAR lv_ch_msg.
          PERFORM compensate_restore_child_orgs USING lv_child_agr abap_false lt_orig_orgs
                                                CHANGING lv_ch_msg.
          lv_err_cnt = lv_err_cnt + 1.
          IF strlen( lv_err_details ) < 180.
            DATA(lv_upd_err_msg) = COND string(
              WHEN lv_ch_msg IS NOT INITIAL THEN |PRGN_UPDATE_DATABASE failed; { lv_ch_msg }|
              ELSE `PRGN_UPDATE_DATABASE failed` ).
            lv_err_details = COND #( WHEN lv_err_details IS INITIAL
                                     THEN |{ lv_child_agr } ({ lv_upd_err_msg })|
                                     ELSE |{ lv_err_details }; { lv_child_agr } ({ lv_upd_err_msg })| ).
          ENDIF.
          CONTINUE.
        ENDIF.
      ELSE.
        ROLLBACK WORK.
        CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
        " Clear gt_roles_enqd cache after ROLLBACK drops _scope = '2' lock, then re-lock inside compensation
        CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
          EXPORTING
            activity_group = lv_child_agr
          EXCEPTIONS
            OTHERS         = 0.
        CLEAR lv_ch_msg.
        PERFORM compensate_restore_child_orgs USING lv_child_agr abap_false lt_orig_orgs
                                              CHANGING lv_ch_msg.
        lv_err_cnt = lv_err_cnt + 1.
        IF strlen( lv_err_details ) < 180.
          DATA(lv_sav_err_msg) = COND string(
            WHEN lv_ch_msg IS NOT INITIAL THEN |SAVE_ORG_LEVELS failed; { lv_ch_msg }|
            ELSE `SAVE_ORG_LEVELS failed` ).
          lv_err_details = COND #( WHEN lv_err_details IS INITIAL
                                   THEN |{ lv_child_agr } ({ lv_sav_err_msg })|
                                   ELSE |{ lv_err_details }; { lv_child_agr } ({ lv_sav_err_msg })| ).
        ENDIF.
        CONTINUE.
      ENDIF.
    ENDIF.

    CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
      EXPORTING
        activity_group = lv_child_agr
      EXCEPTIONS
        OTHERS         = 0.

    " 5. Regenerate derived role runtime profile under explicit enqueue lock
    " Step 4 already filled permitted unmaintained orgs explicitly while exempting $RFC_*
    IF p_genprf = abap_true.
      CALL FUNCTION 'PRGN_ACTIVITY_GROUP_ENQUEUE'
        EXPORTING
          activity_group = lv_child_agr
          chk_setting    = space
          no_dialog      = 'X'
        EXCEPTIONS
          foreign_lock            = 1
          system_error            = 2
          transport_check_problem = 3
          OTHERS                  = 4.
      IF sy-subrc <> 0.
        lv_ch_gen_rc  = sy-subrc.
        lv_ch_gen_err = |locked before profile gen (rc={ sy-subrc })|.
      ELSE.
        CLEAR lt_child_bapi.
        CALL FUNCTION 'SUPRN_DARK_MANIPULATE_PROFILE'
          EXPORTING
            activity_group        = lv_child_agr
            fill_orgs_with_star   = space
            fill_fields_with_star = p_star
            no_dialog             = 'X'
            rebuild_auth_data     = space
            generate_profile      = 'X'
          IMPORTING
            return                = lt_child_bapi
          EXCEPTIONS
            open_auths                    = 1
            no_auth_for_gen               = 2
            no_auths                      = 3
            too_many_auths                = 4
            error_when_generating_profile = 5
            no_auth_for_auth_maint        = 6
            no_auth_for_role_change       = 7
            no_auth_for_prof_creation     = 8
            error_message                 = 9
            OTHERS                        = 10.
        lv_ch_gen_rc = sy-subrc.
        PERFORM format_bapi_message USING lt_child_bapi CHANGING lv_ch_gen_err.
        IF lv_ch_gen_rc = 0 AND lv_ch_gen_err IS INITIAL.
          COMMIT WORK AND WAIT.
        ELSE.
          ROLLBACK WORK.
          CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
          IF lv_ch_gen_err IS INITIAL.
            lv_ch_gen_err = SWITCH #( lv_ch_gen_rc
              WHEN 1 THEN 'open auths'
              WHEN 2 THEN 'S_USER_PRO missing'
              WHEN 6 THEN 'S_USER_VAL "*" missing'
              WHEN 7 THEN 'S_USER_AGR missing'
              WHEN 8 THEN 'S_USER_PRO create missing'
              ELSE |profile gen rc={ lv_ch_gen_rc }| ).
          ENDIF.
        ENDIF.
        CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
          EXPORTING
            activity_group = lv_child_agr
          EXCEPTIONS
            OTHERS         = 0.
      ENDIF.
      " Safety net: force '*' on ALL remaining open non-org fields (incl. Manual 'U' & critical fields)
      IF p_star = abap_true AND lv_ch_gen_rc = 1.
        DATA: lv_ch_sn_chg TYPE abap_bool,
              lv_ch_sn_err TYPE string.
        CLEAR: lv_ch_sn_chg, lv_ch_sn_err.
        PERFORM fill_all_open_auth_fields USING    lv_child_agr
                                          CHANGING lv_ch_sn_chg lv_ch_sn_err.
        IF lv_ch_sn_chg = abap_true AND lv_ch_sn_err IS INITIAL.
          CALL FUNCTION 'PRGN_ACTIVITY_GROUP_ENQUEUE'
            EXPORTING
              activity_group          = lv_child_agr
              chk_setting             = space
              no_dialog               = 'X'
            EXCEPTIONS
              foreign_lock            = 1
              system_error            = 2
              transport_check_problem = 3
              OTHERS                  = 4.
          IF sy-subrc = 0.
            CLEAR: lt_child_bapi, lv_ch_gen_err.
            CALL FUNCTION 'SUPRN_DARK_MANIPULATE_PROFILE'
              EXPORTING
                activity_group        = lv_child_agr
                fill_orgs_with_star   = space
                fill_fields_with_star = 'X'
                no_dialog             = 'X'
                rebuild_auth_data     = space
                generate_profile      = 'X'
              IMPORTING
                return                = lt_child_bapi
              EXCEPTIONS
                open_auths                    = 1
                no_auth_for_gen               = 2
                no_auths                      = 3
                too_many_auths                = 4
                error_when_generating_profile = 5
                no_auth_for_auth_maint        = 6
                no_auth_for_role_change       = 7
                no_auth_for_prof_creation     = 8
                error_message                 = 9
                OTHERS                        = 10.
            lv_ch_gen_rc = sy-subrc.
            PERFORM format_bapi_message USING lt_child_bapi CHANGING lv_ch_gen_err.
            IF lv_ch_gen_rc = 0 AND lv_ch_gen_err IS INITIAL.
              COMMIT WORK AND WAIT.
            ELSE.
              ROLLBACK WORK.
              CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
              IF lv_ch_gen_err IS INITIAL.
                lv_ch_gen_err = |profile gen retry rc={ lv_ch_gen_rc }|.
              ENDIF.
            ENDIF.
            CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
              EXPORTING
                activity_group = lv_child_agr
              EXCEPTIONS
                OTHERS         = 0.
          ENDIF.
        ELSEIF lv_ch_sn_err IS NOT INITIAL.
          lv_ch_gen_err = |{ lv_ch_gen_err }; { lv_ch_sn_err }|.
        ENDIF.
      ENDIF.
      IF lv_ch_gen_err IS NOT INITIAL.
        lv_err_cnt = lv_err_cnt + 1.
        IF strlen( lv_err_details ) < 180.
          lv_err_details = COND #( WHEN lv_err_details IS INITIAL
                                   THEN |{ lv_child_agr } ({ lv_ch_gen_err })|
                                   ELSE |{ lv_err_details }; { lv_child_agr } ({ lv_ch_gen_err })| ).
        ENDIF.
        CONTINUE.
      ENDIF.
    ENDIF.

    IF lv_role_list IS INITIAL.
      lv_role_list = lv_child_agr.
    ELSE.
      CONCATENATE lv_role_list ',' lv_child_agr INTO lv_role_list SEPARATED BY space.
    ENDIF.
    lv_succ_cnt = lv_succ_cnt + 1.
  ENDLOOP.

  cv_der_roles = lv_role_list.
  cv_err_cnt   = lv_err_cnt.

  IF lv_err_cnt = 0.
    cv_der_summary = |Adjusted { lv_succ_cnt } child role(s) [{ lv_role_list }] (org levels preserved{ COND string( WHEN lv_tot_rest_man > 0 THEN |, { lv_tot_rest_man } derived-only manual obj kept| ELSE `` ) }).|.
  ELSE.
    cv_der_summary = |Adjusted { lv_succ_cnt } child role(s) [{ lv_role_list }]; { lv_err_cnt } role(s) failed: { lv_err_details }.|.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form set_role_description
*&---------------------------------------------------------------------*
* Sets role description via standard PFCG FM (preserves long text lines
* > '00000' when updating existing roles)
*&---------------------------------------------------------------------*
FORM set_role_description USING    iv_agr_name      TYPE agr_name
                                   iv_desc          TYPE csequence
                                   iv_preserve_long TYPE abap_bool
                          CHANGING ev_warn          TYPE string.
  DATA: lt_texts TYPE STANDARD TABLE OF agr_texts,
        lt_ret   TYPE bapiret2_t,
        lv_rc    TYPE sy-subrc.
  CLEAR: lt_texts, lt_ret, ev_warn.

  IF iv_preserve_long = abap_true.
    SELECT * FROM agr_texts INTO TABLE @lt_texts
      WHERE agr_name = @iv_agr_name
        AND spras    = @sy-langu
        AND line     > '00000'
      ORDER BY line.
  ENDIF.

  INSERT VALUE agr_texts(
    spras = sy-langu
    line  = '00000'
    text  = iv_desc
  ) INTO lt_texts INDEX 1.

  CALL FUNCTION 'PRGN_RFC_CHANGE_TEXTS'
    EXPORTING
      activity_group                = iv_agr_name
      no_dialog                     = 'X'
    TABLES
      texts                         = lt_texts
      return                        = lt_ret
    EXCEPTIONS
      activity_group_enqueued       = 1
      activity_group_does_not_exist = 2
      namespace_problem             = 3
      not_authorized                = 4
      wrong_language                = 5
      OTHERS                        = 6.
  lv_rc = sy-subrc.

  DATA: lv_err_msg  TYPE string,
        lv_warn_msg TYPE string.
  CLEAR: lv_err_msg, lv_warn_msg.
  LOOP AT lt_ret INTO DATA(ls_r).
    IF ls_r-type CA 'EAX'.
      IF lv_err_msg IS INITIAL.
        lv_err_msg = ls_r-message.
      ELSE.
        lv_err_msg = |{ lv_err_msg }; { ls_r-message }|.
      ENDIF.
    ELSEIF ls_r-type = 'W'.
      IF lv_warn_msg IS INITIAL.
        lv_warn_msg = ls_r-message.
      ELSE.
        lv_warn_msg = |{ lv_warn_msg }; { ls_r-message }|.
      ENDIF.
    ENDIF.
  ENDLOOP.
  IF lv_rc <> 0 AND lv_err_msg IS INITIAL.
    lv_err_msg = |PRGN_RFC_CHANGE_TEXTS failed (rc={ lv_rc }).|.
  ENDIF.
  IF lv_rc <> 0 OR lv_err_msg IS NOT INITIAL.
    ev_warn = COND #( WHEN lv_warn_msg IS NOT INITIAL
                      THEN |{ lv_err_msg }; [W] { lv_warn_msg }|
                      ELSE lv_err_msg ).
    ROLLBACK WORK.
    CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
  ELSEIF lv_warn_msg IS NOT INITIAL.
    ev_warn = |[W] { lv_warn_msg }|.
  ENDIF.
ENDFORM.

*----------------------------------------------------------------------*
* 5. ALV EVENT HANDLER DEFINITION & IMPLEMENTATION
*----------------------------------------------------------------------*
CLASS lcl_alv_event_handler DEFINITION.
  PUBLIC SECTION.
    CLASS-METHODS on_link_click FOR EVENT link_click OF cl_salv_events_table
      IMPORTING row column.
ENDCLASS.

CLASS lcl_alv_event_handler IMPLEMENTATION.
  METHOD on_link_click.
    READ TABLE gt_results INTO DATA(ls_row) INDEX row.
    IF sy-subrc = 0 AND column = 'AGR_NAME' AND ls_row-agr_name IS NOT INITIAL.
      TRY.
          SET PARAMETER ID 'AGR' FIELD ls_row-agr_name.
          CALL TRANSACTION 'PFCG' WITH AUTHORITY-CHECK AND SKIP FIRST SCREEN.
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

      lo_functions = lo_alv->get_functions( ).
      lo_functions->set_all( abap_true ).

      lo_cols = lo_alv->get_columns( ).
      lo_cols->set_optimize( abap_true ).

      " Status column
      lo_col ?= lo_cols->get_column( 'STATUS' ).
      lo_col->set_short_text( 'Status' ).
      lo_col->set_medium_text( 'Status' ).
      lo_col->set_long_text( 'Status' ).
      lo_col->set_alignment( if_salv_c_alignment=>centered ).

      " Action column
      lo_col ?= lo_cols->get_column( 'ACTION' ).
      lo_col->set_short_text( 'Action' ).
      lo_col->set_medium_text( 'Execution Action' ).
      lo_col->set_long_text( 'Execution Action' ).

      " Role Name column (Hotspot to PFCG)
      lo_col ?= lo_cols->get_column( 'AGR_NAME' ).
      lo_col->set_short_text( 'Role ID' ).
      lo_col->set_medium_text( 'Role Name (PFCG)' ).
      lo_col->set_long_text( 'Role Name (Click to open PFCG)' ).
      lo_col->set_cell_type( if_salv_c_cell_type=>hotspot ).

      " Role Description
      lo_col ?= lo_cols->get_column( 'ROLE_DESC' ).
      lo_col->set_short_text( 'Role Desc' ).
      lo_col->set_medium_text( 'Role Description' ).
      lo_col->set_long_text( 'Role Description' ).

      " Menu Folder
      lo_col ?= lo_cols->get_column( 'FOLDER_NAME' ).
      lo_col->set_short_text( 'Folder' ).
      lo_col->set_medium_text( 'Menu Folder' ).
      lo_col->set_long_text( 'Menu Folder Name' ).

      " TCode Count
      lo_col ?= lo_cols->get_column( 'TCODE_CNT' ).
      lo_col->set_short_text( 'TC Cnt' ).
      lo_col->set_medium_text( 'TCode Count' ).
      lo_col->set_long_text( 'Assigned TCode Count' ).
      lo_col->set_alignment( if_salv_c_alignment=>centered ).

      " TCodes List
      lo_col ?= lo_cols->get_column( 'TCODES' ).
      lo_col->set_short_text( 'TC List' ).
      lo_col->set_medium_text( 'TCodes in File' ).
      lo_col->set_long_text( 'Assigned Transaction Codes in File' ).
      lo_col->set_output_length( 40 ).

      " Added TCodes (Synchronized)
      TRY.
          lo_col ?= lo_cols->get_column( 'TCODES_ADD' ).
          lo_col->set_short_text( 'Added TC' ).
          lo_col->set_medium_text( 'Added TCodes' ).
          lo_col->set_long_text( 'TCodes Added to Menu' ).
          lo_col->set_output_length( 30 ).
        CATCH cx_salv_not_found.
      ENDTRY.

      " Removed TCodes (Synchronized)
      TRY.
          lo_col ?= lo_cols->get_column( 'TCODES_DEL' ).
          lo_col->set_short_text( 'Removed TC' ).
          lo_col->set_medium_text( 'Removed TCodes' ).
          lo_col->set_long_text( 'Surplus TCodes Removed from Role' ).
          lo_col->set_output_length( 30 ).
        CATCH cx_salv_not_found.
      ENDTRY.

      " Invalid TCodes (Not in TSTC)
      TRY.
          lo_col ?= lo_cols->get_column( 'INVALID_TCODES' ).
          lo_col->set_short_text( 'Invalid TC' ).
          lo_col->set_medium_text( 'Invalid TCodes' ).
          lo_col->set_long_text( 'Invalid TCodes (Not in TSTC)' ).
          lo_col->set_output_length( 40 ).
        CATCH cx_salv_not_found.
      ENDTRY.

      " Derived Roles
      TRY.
          lo_col ?= lo_cols->get_column( 'DERIVED_ROLES' ).
          lo_col->set_short_text( 'Derived' ).
          lo_col->set_medium_text( 'Derived Roles' ).
          lo_col->set_long_text( 'Adjusted Child Derived Roles' ).
          lo_col->set_output_length( 40 ).
        CATCH cx_salv_not_found.
      ENDTRY.

      " Auth Profile
      lo_col ?= lo_cols->get_column( 'PROFILE' ).
      lo_col->set_short_text( 'Profile' ).
      lo_col->set_medium_text( 'Auth Profile' ).
      lo_col->set_long_text( 'Generated Auth Profile' ).

      " Details Message
      lo_col ?= lo_cols->get_column( 'MESSAGE' ).
      lo_col->set_short_text( 'Message' ).
      lo_col->set_medium_text( 'Execution Details' ).
      lo_col->set_long_text( 'Execution Status & Details' ).
      lo_col->set_output_length( 255 ).

      " Register Hotspot Event Handler
      lo_events = lo_alv->get_event( ).
      SET HANDLER lcl_alv_event_handler=>on_link_click FOR lo_events.

      lo_alv->display( ).

    CATCH cx_salv_msg cx_salv_not_found INTO DATA(lx_salv).
      MESSAGE lx_salv->get_text( ) TYPE 'E'.
  ENDTRY.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form restore_1251_org_bindings
*&---------------------------------------------------------------------*
* Ensures all Org Level fields in AGR_1251 are bound to their respective
* Org Variable ($VARBL) with MODIFIED = 'S' and NEU = 'O', never left as '-1'
* or marked as Manual ('U').
*&---------------------------------------------------------------------*
FORM restore_1251_org_bindings USING    iv_agr_name    TYPE agr_name
                                        iv_already_enq TYPE abap_bool
                               CHANGING ev_err         TYPE string.
  TYPES: BEGIN OF ty_obj_auth_key,
           object TYPE xuobject,
           auth   TYPE xuauth,
         END OF ty_obj_auth_key,
         BEGIN OF ty_obj_auth_fld,
           object TYPE xuobject,
           auth   TYPE xuauth,
           field  TYPE xufield,
         END OF ty_obj_auth_fld.

  DATA: lt_pt1251         TYPE STANDARD TABLE OF pt1251,
        lt_clean          TYPE STANDARD TABLE OF pt1251,
        lt_pt1250         TYPE STANDARD TABLE OF pt1250,
        lt_seen_key       TYPE HASHED TABLE OF string WITH UNIQUE KEY table_line,
        lt_act_hdr        TYPE HASHED TABLE OF ty_obj_auth_key WITH UNIQUE KEY object auth,
        lt_healed_auths   TYPE HASHED TABLE OF ty_obj_auth_key WITH UNIQUE KEY object auth,
        lt_decoupled_flds TYPE HASHED TABLE OF ty_obj_auth_fld WITH UNIQUE KEY object auth field,
        lv_key            TYPE string,
        lv_mod51          TYPE abap_bool,
        lv_mod50          TYPE abap_bool.

  CLEAR: lt_pt1251, lt_clean, lt_pt1250, lt_seen_key, lt_act_hdr,
         lt_healed_auths, lt_decoupled_flds, lv_mod51, lv_mod50, ev_err.

  IF gt_usorg_map IS INITIAL.
    RETURN.
  ENDIF.

  IF iv_already_enq = abap_false.
    CALL FUNCTION 'PRGN_ACTIVITY_GROUP_ENQUEUE'
      EXPORTING
        activity_group = iv_agr_name
        chk_setting    = space
        no_dialog      = 'X'
      EXCEPTIONS
        foreign_lock            = 1
        system_error            = 2
        transport_check_problem = 3
        OTHERS                  = 4.
    IF sy-subrc <> 0.
      ev_err = |Role '{ iv_agr_name }' is locked during $VARBL repair (rc={ sy-subrc }).|.
      RETURN.
    ENDIF.
  ENDIF.

  DO 1 TIMES.
    CALL FUNCTION 'PRGN_CLEAR_BUFFER'.

    CALL FUNCTION 'PRGN_1250_READ_AUTH_DATA'
      EXPORTING
        activity_group    = iv_agr_name
        no_texts          = 'X'
      TABLES
        auth_data         = lt_pt1250
      EXCEPTIONS
        no_data_available = 1
        OTHERS            = 2.
    IF sy-subrc = 2.
      ev_err = |PRGN_1250_READ_AUTH_DATA failed for '{ iv_agr_name }' (rc=2).|.
      EXIT.
    ENDIF.
    IF sy-subrc <> 0 OR lt_pt1250 IS INITIAL.
      EXIT.
    ENDIF.

    CALL FUNCTION 'PRGN_1251_READ_FIELD_VALUES'
      EXPORTING
        activity_group    = iv_agr_name
      TABLES
        field_values      = lt_pt1251
      EXCEPTIONS
        no_data_available = 1
        OTHERS            = 2.
    IF sy-subrc = 2.
      ev_err = |PRGN_1251_READ_FIELD_VALUES failed for '{ iv_agr_name }' (rc=2).|.
      EXIT.
    ENDIF.
    IF sy-subrc <> 0 OR lt_pt1251 IS INITIAL.
      EXIT.
    ENDIF.

    LOOP AT lt_pt1250 INTO DATA(ls_hdr_act) WHERE deleted = space AND copied <> 'I'.
      INSERT VALUE ty_obj_auth_key(
        object = ls_hdr_act-object auth = ls_hdr_act-auth ) INTO TABLE lt_act_hdr.
    ENDLOOP.

    " Pre-scan: identify any (object, auth, field) having a concrete 'S'/'G'/'M'/'U' value
    " (preserves concrete SU24 proposals & decoupled overrides; never confuse '$TMP' with $VARBL!)
    LOOP AT lt_pt1251 INTO DATA(ls_pre).
      IF ls_pre-deleted <> space OR ls_pre-copied = 'I'.
        CONTINUE.
      ENDIF.
      IF NOT line_exists( lt_act_hdr[ object = ls_pre-object auth = ls_pre-auth ] ).
        CONTINUE.
      ENDIF.
      READ TABLE gt_usorg_map INTO DATA(ls_uo_pre) WITH TABLE KEY field = ls_pre-field.
      IF sy-subrc <> 0.
        CONTINUE.
      ENDIF.
      IF ( ls_pre-modified = 'S' OR ls_pre-modified = 'G'
           OR ls_pre-modified = 'M' OR ls_pre-modified = 'U' )
         AND ( ( ls_pre-low IS NOT INITIAL AND ls_pre-low <> '-1'
                 AND ls_pre-low <> '$' AND ls_pre-low <> ls_uo_pre-varbl )
               OR ls_pre-high IS NOT INITIAL ).
        INSERT VALUE ty_obj_auth_fld(
          object = ls_pre-object auth = ls_pre-auth field = ls_pre-field )
          INTO TABLE lt_decoupled_flds.
      ENDIF.
    ENDLOOP.

    " SAPLSUPRN LSUPRNF1H: AGR_1251 $VARBL rows MUST have MODIFIED = 'S' (even under 'U' header!)
    LOOP AT lt_pt1251 INTO DATA(ls_f51).
      IF ls_f51-deleted = space AND ls_f51-copied <> 'I'.
        IF NOT line_exists( lt_act_hdr[ object = ls_f51-object auth = ls_f51-auth ] ).
          APPEND ls_f51 TO lt_clean.
          CONTINUE.
        ENDIF.
        READ TABLE gt_usorg_map INTO DATA(ls_uo) WITH TABLE KEY field = ls_f51-field.
        IF sy-subrc = 0.
          IF line_exists( lt_decoupled_flds[
               object = ls_f51-object auth = ls_f51-auth field = ls_f51-field ] ).
            IF ( ls_f51-low IS INITIAL OR ls_f51-low = '-1'
                 OR ls_f51-low = '$' OR ls_f51-low = ls_uo-varbl )
               AND ls_f51-high IS INITIAL.
              lv_mod51 = abap_true.
              INSERT VALUE ty_obj_auth_key( object = ls_f51-object auth = ls_f51-auth )
                INTO TABLE lt_healed_auths.
              CONTINUE.
            ENDIF.
            APPEND ls_f51 TO lt_clean.
            CONTINUE.
          ENDIF.

          lv_key = |{ ls_f51-object }:{ ls_f51-auth }:{ ls_f51-field }|.
          IF line_exists( lt_seen_key[ table_line = lv_key ] ).
            lv_mod51 = abap_true.
            INSERT VALUE ty_obj_auth_key( object = ls_f51-object auth = ls_f51-auth )
              INTO TABLE lt_healed_auths.
            CONTINUE.
          ENDIF.
          INSERT lv_key INTO TABLE lt_seen_key.
          IF ls_f51-low <> ls_uo-varbl OR ls_f51-high IS NOT INITIAL
             OR ls_f51-modified <> 'S'.
            ls_f51-low      = ls_uo-varbl.
            ls_f51-high     = space.
            ls_f51-modified = 'S'.
            ls_f51-neu      = 'O'.
            lv_mod51        = abap_true.
            INSERT VALUE ty_obj_auth_key( object = ls_f51-object auth = ls_f51-auth )
              INTO TABLE lt_healed_auths.
          ENDIF.
        ENDIF.
      ENDIF.
      APPEND ls_f51 TO lt_clean.
    ENDLOOP.
    lt_pt1251 = lt_clean.

    IF lt_pt1250 IS NOT INITIAL AND lt_healed_auths IS NOT INITIAL.
      " Only normalize 'M' (Changed) headers that were actually healed; NEVER touch unrelated 'M' or 'U'
      LOOP AT lt_pt1250 ASSIGNING FIELD-SYMBOL(<ls_a50>)
        WHERE deleted = space AND copied <> 'I' AND modified = 'M'.
        IF NOT line_exists( lt_healed_auths[ object = <ls_a50>-object auth = <ls_a50>-auth ] ).
          CONTINUE.
        ENDIF.
        DATA(lv_has_m) = abap_false.
        DATA(lv_has_g) = abap_false.
        LOOP AT lt_pt1251 TRANSPORTING NO FIELDS
          WHERE object = <ls_a50>-object AND auth = <ls_a50>-auth
            AND modified = 'M' AND deleted = space AND copied <> 'I'.
          lv_has_m = abap_true.
          EXIT.
        ENDLOOP.
        IF lv_has_m = abap_false.
          LOOP AT lt_pt1251 TRANSPORTING NO FIELDS
            WHERE object = <ls_a50>-object AND auth = <ls_a50>-auth
              AND modified = 'G' AND deleted = space AND copied <> 'I'.
            lv_has_g = abap_true.
            EXIT.
          ENDLOOP.
          <ls_a50>-modified = COND #( WHEN lv_has_g = abap_true THEN 'G' ELSE 'S' ).
          <ls_a50>-neu      = 'O'.
          lv_mod50          = abap_true.
        ENDIF.
      ENDLOOP.
    ENDIF.

    IF lv_mod51 = abap_true OR lv_mod50 = abap_true.
      CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
      IF lv_mod51 = abap_true.
        CALL FUNCTION 'PRGN_1251_SAVE_FIELD_VALUES'
          EXPORTING
            activity_group = iv_agr_name
          TABLES
            field_values   = lt_pt1251
          EXCEPTIONS
            OTHERS         = 1.
        IF sy-subrc <> 0.
          ev_err = |PRGN_1251_SAVE_FIELD_VALUES failed for '{ iv_agr_name }' (rc={ sy-subrc }).|.
        ENDIF.
      ENDIF.
      IF ev_err IS INITIAL AND lv_mod50 = abap_true.
        CALL FUNCTION 'PRGN_1250_SAVE_AUTH_DATA'
          EXPORTING
            activity_group = iv_agr_name
          TABLES
            auth_data      = lt_pt1250
          EXCEPTIONS
            OTHERS         = 1.
        IF sy-subrc <> 0.
          ev_err = |PRGN_1250_SAVE_AUTH_DATA failed for '{ iv_agr_name }' (rc={ sy-subrc }).|.
        ENDIF.
      ENDIF.
      IF ev_err IS INITIAL.
        CALL FUNCTION 'PRGN_SET_ACTGROUP_TIMESTAMP'
          EXPORTING
            activity_group = iv_agr_name
            no_commit      = 'X'
          EXCEPTIONS
            OTHERS         = 0.
        CALL FUNCTION 'PRGN_UPDATE_DATABASE'
          EXCEPTIONS
            OTHERS = 1.
        IF sy-subrc <> 0.
          ev_err = |PRGN_UPDATE_DATABASE failed during $VARBL repair for '{ iv_agr_name }' (rc={ sy-subrc }).|.
        ENDIF.
      ENDIF.
      IF ev_err IS INITIAL.
        COMMIT WORK AND WAIT.
      ELSE.
        ROLLBACK WORK.
        CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
      ENDIF.
    ENDIF.
  ENDDO.

  IF iv_already_enq = abap_false.
    CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
      EXPORTING
        activity_group = iv_agr_name
      EXCEPTIONS
        OTHERS         = 0.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form compensate_restore_child_orgs
*&---------------------------------------------------------------------*
FORM compensate_restore_child_orgs USING    iv_role        TYPE agr_name
                                            iv_already_enq TYPE abap_bool
                                            it_orig_orgs   TYPE ty_t_agr_1252
                                   CHANGING cv_note        TYPE string.
  DATA: lt_pt1252_cmp TYPE STANDARD TABLE OF pt1252,
        lt_pt1252_db  TYPE STANDARD TABLE OF pt1252,
        lt_db_1252    TYPE STANDARD TABLE OF agr_1252,
        lv_err_cmp    TYPE abap_bool.

  CLEAR: cv_note, lt_pt1252_cmp, lt_pt1252_db, lt_db_1252, lv_err_cmp.

  IF it_orig_orgs IS INITIAL.
    RETURN.
  ENDIF.

  LOOP AT it_orig_orgs INTO DATA(ls_comp_o).
    APPEND VALUE pt1252(
      varbl = ls_comp_o-varbl
      low   = ls_comp_o-low
      high  = ls_comp_o-high
    ) TO lt_pt1252_cmp.
  ENDLOOP.
  SORT lt_pt1252_cmp BY varbl low high.
  DELETE ADJACENT DUPLICATES FROM lt_pt1252_cmp COMPARING varbl low high.

  SELECT * FROM agr_1252 INTO TABLE @lt_db_1252
    WHERE agr_name = @iv_role
    ORDER BY counter.
  LOOP AT lt_db_1252 INTO DATA(ls_db_o).
    APPEND VALUE pt1252(
      varbl = ls_db_o-varbl
      low   = ls_db_o-low
      high  = ls_db_o-high
    ) TO lt_pt1252_db.
  ENDLOOP.
  SORT lt_pt1252_db BY varbl low high.
  DELETE ADJACENT DUPLICATES FROM lt_pt1252_db COMPARING varbl low high.

  IF lt_pt1252_db = lt_pt1252_cmp.
    RETURN.
  ENDIF.

  IF iv_already_enq = abap_false.
    CALL FUNCTION 'PRGN_ACTIVITY_GROUP_ENQUEUE'
      EXPORTING
        activity_group = iv_role
        chk_setting    = space
        no_dialog      = 'X'
      EXCEPTIONS
        foreign_lock            = 1
        system_error            = 2
        transport_check_problem = 3
        OTHERS                  = 4.
    IF sy-subrc <> 0.
      cv_note = |Compensation failed: enqueue '{ iv_role }' rc={ sy-subrc }|.
      RETURN.
    ENDIF.
  ENDIF.

  CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
  CALL FUNCTION 'PRGN_1252_SAVE_ORG_LEVELS'
    EXPORTING
      activity_group = iv_role
    TABLES
      org_levels     = lt_pt1252_cmp
    EXCEPTIONS
      OTHERS         = 1.
  IF sy-subrc <> 0.
    lv_err_cmp = abap_true.
  ENDIF.

  IF lv_err_cmp = abap_false.
    CALL FUNCTION 'PRGN_SET_ACTGROUP_TIMESTAMP'
      EXPORTING
        activity_group = iv_role
        no_commit      = 'X'
      EXCEPTIONS
        OTHERS         = 0.
    CALL FUNCTION 'PRGN_UPDATE_DATABASE'
      EXCEPTIONS
        OTHERS = 1.
    IF sy-subrc <> 0.
      lv_err_cmp = abap_true.
    ENDIF.
  ENDIF.

  IF lv_err_cmp = abap_false.
    COMMIT WORK AND WAIT.
    cv_note = |restored { lines( lt_pt1252_cmp ) } original AGR_1252 row(s)|.
  ELSE.
    ROLLBACK WORK.
    CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
    cv_note = |CRITICAL: failed to restore original AGR_1252 row(s)|.
  ENDIF.

  IF iv_already_enq = abap_false.
    CALL FUNCTION 'PRGN_ACTIVITY_GROUP_DEQUEUE'
      EXPORTING
        activity_group = iv_role
      EXCEPTIONS
        OTHERS         = 0.
  ENDIF.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form normalize_single_folder_menu
*&---------------------------------------------------------------------*
* Enforces exactly 1 root folder (object_id >= 2, parent_id = 1, menu_level = 1) named
* iv_target_desc, moves all non-folder nodes (TCodes etc.) inside it
* (menu_level = 2), and removes all extra folders.
* Note: In AGR_HIER/AGR_SHIER, OBJECT_ID=1 is SAP's implicit virtual root;
* PRGN_STRU_PROCESS_STRUCTURE drops any node unreachable from PARENT_ID=1.
*&---------------------------------------------------------------------*
FORM normalize_single_folder_menu USING    iv_target_desc TYPE agr_title
                                  CHANGING ct_nodes       TYPE ty_t_agr_shier
                                           ct_texts       TYPE ty_t_agr_shiert
                                           ev_changed     TYPE abap_bool
                                           ev_summary     TYPE string.
  DATA: lv_main_id     TYPE menu_num_8,
        lv_max_id      TYPE menu_num_8,
        lv_sort        TYPE menu_num_8,
        lv_created_fld TYPE abap_bool,
        lv_renamed     TYPE abap_bool,
        lv_moved_cnt   TYPE i,
        lv_del_fld_cnt TYPE i,
        lv_best_sort   TYPE menu_num_8,
        lt_extra_flds  TYPE STANDARD TABLE OF menu_num_8,
        lt_parts       TYPE STANDARD TABLE OF string.

  CLEAR: ev_changed, ev_summary, lv_main_id, lv_max_id, lv_sort,
         lv_created_fld, lv_renamed, lv_moved_cnt, lv_del_fld_cnt,
         lv_best_sort, lt_extra_flds, lt_parts.

  IF ct_nodes IS INITIAL.
    RETURN.
  ENDIF.

  lv_max_id = 1.
  LOOP AT ct_nodes INTO DATA(ls_scan).
    IF ls_scan-object_id > lv_max_id.
      lv_max_id = ls_scan-object_id.
    ENDIF.
  ENDLOOP.

  " Priority 1: Root folder whose text in sy-langu matches iv_target_desc
  IF iv_target_desc IS NOT INITIAL.
    LOOP AT ct_nodes INTO DATA(ls_f1) WHERE parent_id = 1 AND folder = 'X' AND object_id > 1.
      READ TABLE ct_texts WITH KEY object_id = ls_f1-object_id spras = sy-langu text = iv_target_desc
        TRANSPORTING NO FIELDS.
      IF sy-subrc = 0.
        lv_main_id = ls_f1-object_id.
        EXIT.
      ENDIF.
    ENDLOOP.
  ENDIF.

  " Priority 2: First root folder (lowest sort_order)
  IF lv_main_id IS INITIAL.
    lv_best_sort = '99999999'.
    LOOP AT ct_nodes INTO DATA(ls_f2) WHERE parent_id = 1 AND folder = 'X' AND object_id > 1.
      IF lv_main_id IS INITIAL OR ls_f2-sort_order < lv_best_sort.
        lv_main_id   = ls_f2-object_id.
        lv_best_sort = ls_f2-sort_order.
      ENDIF.
    ENDLOOP.
  ENDIF.

  " Priority 3: First folder anywhere (excluding reserved virtual root id <= 1)
  IF lv_main_id IS INITIAL.
    LOOP AT ct_nodes INTO DATA(ls_f3) WHERE folder = 'X' AND object_id > 1.
      lv_main_id = ls_f3-object_id.
      EXIT.
    ENDLOOP.
  ENDIF.

  " Create root folder if none exists (must sit under SAP virtual root PARENT_ID=1 with OBJECT_ID>=2)
  IF lv_main_id IS INITIAL.
    lv_max_id  = lv_max_id + 1.
    lv_main_id = lv_max_id.
    APPEND VALUE agr_shier(
      object_id  = lv_main_id
      parent_id  = 1
      menu_level = 1
      sort_order = 10
      folder     = 'X'
    ) TO ct_nodes.
    DATA(ls_nf_txt) = VALUE agr_shiert(
      object_id = lv_main_id
      spras     = sy-langu
      text      = iv_target_desc
    ).
    APPEND ls_nf_txt TO ct_texts.
    IF sy-langu NE 'E'.
      ls_nf_txt-spras = 'E'.
      APPEND ls_nf_txt TO ct_texts.
    ENDIF.
    lv_created_fld = abap_true.
    ev_changed     = abap_true.
  ELSE.
    " Ensure main folder sits directly under SAP virtual root (parent_id = 1, menu_level = 1)
    READ TABLE ct_nodes ASSIGNING FIELD-SYMBOL(<ls_mf>) WITH KEY object_id = lv_main_id.
    IF sy-subrc = 0.
      IF <ls_mf>-parent_id <> 1 OR <ls_mf>-menu_level <> 1 OR <ls_mf>-sort_order <> 10.
        <ls_mf>-parent_id  = 1.
        <ls_mf>-menu_level = 1.
        <ls_mf>-sort_order = 10.
        ev_changed         = abap_true.
      ENDIF.
    ENDIF.

    " Sync main folder text to iv_target_desc (sy-langu, and 'E' if different)
    IF iv_target_desc IS NOT INITIAL.
      READ TABLE ct_texts ASSIGNING FIELD-SYMBOL(<ls_mt_l>)
        WITH KEY object_id = lv_main_id spras = sy-langu.
      IF sy-subrc = 0.
        IF <ls_mt_l>-text <> iv_target_desc.
          <ls_mt_l>-text = iv_target_desc.
          lv_renamed     = abap_true.
          ev_changed     = abap_true.
        ENDIF.
      ELSE.
        APPEND VALUE agr_shiert(
          object_id = lv_main_id
          spras     = sy-langu
          text      = iv_target_desc
        ) TO ct_texts.
        lv_renamed = abap_true.
        ev_changed = abap_true.
      ENDIF.

      IF sy-langu NE 'E'.
        READ TABLE ct_texts ASSIGNING FIELD-SYMBOL(<ls_mt_e>)
          WITH KEY object_id = lv_main_id spras = 'E'.
        IF sy-subrc = 0.
          IF <ls_mt_e>-text <> iv_target_desc.
            <ls_mt_e>-text = iv_target_desc.
            lv_renamed     = abap_true.
            ev_changed     = abap_true.
          ENDIF.
        ELSE.
          APPEND VALUE agr_shiert(
            object_id = lv_main_id
            spras     = 'E'
            text      = iv_target_desc
          ) TO ct_texts.
          lv_renamed = abap_true.
          ev_changed = abap_true.
        ENDIF.
      ENDIF.
    ENDIF.
  ENDIF.

  " Move ALL non-folder nodes (TCodes etc.) under the single root folder (menu_level = 2)
  LOOP AT ct_nodes ASSIGNING FIELD-SYMBOL(<ls_nd>) WHERE folder = space.
    IF <ls_nd>-object_id <= 1.
      DATA(lv_old_nd_id) = <ls_nd>-object_id.
      lv_max_id = lv_max_id + 1.
      <ls_nd>-object_id = lv_max_id.
      LOOP AT ct_texts ASSIGNING FIELD-SYMBOL(<ls_ndt>) WHERE object_id = lv_old_nd_id.
        <ls_ndt>-object_id = lv_max_id.
      ENDLOOP.
      ev_changed = abap_true.
    ENDIF.
    IF <ls_nd>-parent_id <> lv_main_id OR <ls_nd>-menu_level <> 2.
      <ls_nd>-parent_id  = lv_main_id.
      <ls_nd>-menu_level = 2.
      lv_moved_cnt       = lv_moved_cnt + 1.
      ev_changed         = abap_true.
    ENDIF.
  ENDLOOP.

  " Collect and delete ALL extra folders
  LOOP AT ct_nodes INTO DATA(ls_exf) WHERE folder = 'X' AND object_id <> lv_main_id.
    APPEND ls_exf-object_id TO lt_extra_flds.
  ENDLOOP.
  LOOP AT lt_extra_flds INTO DATA(lv_eid).
    DELETE ct_nodes WHERE object_id = lv_eid.
    DELETE ct_texts WHERE object_id = lv_eid.
    lv_del_fld_cnt = lv_del_fld_cnt + 1.
    ev_changed     = abap_true.
  ENDLOOP.

  " Normalize child sort_order when structure changed
  IF lv_created_fld = abap_true OR lv_moved_cnt > 0 OR lv_del_fld_cnt > 0.
    lv_sort = 0.
    LOOP AT ct_nodes ASSIGNING FIELD-SYMBOL(<ls_ch>) WHERE parent_id = lv_main_id.
      lv_sort = lv_sort + 10.
      <ls_ch>-sort_order = lv_sort.
    ENDLOOP.
  ENDIF.

  IF lv_created_fld = abap_true.
    APPEND |Created folder '{ iv_target_desc }'| TO lt_parts.
  ELSEIF lv_renamed = abap_true.
    APPEND |Renamed folder to '{ iv_target_desc }'| TO lt_parts.
  ENDIF.
  IF lv_moved_cnt > 0.
    APPEND |Moved { lv_moved_cnt } TCode(s) into folder| TO lt_parts.
  ENDIF.
  IF lv_del_fld_cnt > 0.
    APPEND |Removed { lv_del_fld_cnt } extra folder(s)| TO lt_parts.
  ENDIF.
  LOOP AT lt_parts INTO DATA(lv_p).
    ev_summary = COND #( WHEN ev_summary IS INITIAL THEN lv_p ELSE |{ ev_summary }; { lv_p }| ).
  ENDLOOP.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form check_derived_auth_drift
*&---------------------------------------------------------------------*
* Detects whether any child Derived role is missing active Master auth
* objects/non-org values (incl. Master manual 'U') or has non-GREEN LED.
*&---------------------------------------------------------------------*
FORM check_derived_auth_drift USING    iv_master      TYPE agr_name
                              CHANGING ev_drift       TYPE abap_bool
                                       ev_drift_roles TYPE string.
  DATA: lt_children TYPE STANDARD TABLE OF agr_name,
        lt_m50      TYPE ty_t_pt1250,
        lt_m51      TYPE ty_t_pt1251,
        lt_c50      TYPE ty_t_pt1250,
        lt_c51      TYPE ty_t_pt1251,
        lt_m_sigs   TYPE HASHED TABLE OF string WITH UNIQUE KEY table_line,
        lt_c_sigs   TYPE HASHED TABLE OF string WITH UNIQUE KEY table_line,
        lt_m_act    TYPE HASHED TABLE OF string WITH UNIQUE KEY table_line,
        lt_c_act    TYPE HASHED TABLE OF string WITH UNIQUE KEY table_line,
        lv_sig      TYPE string,
        lv_col      TYPE char10,
        lv_msg      TYPE char200,
        lv_ch_drf   TYPE abap_bool.

  CLEAR: ev_drift, ev_drift_roles.

  SELECT agr_name FROM agr_define INTO TABLE @lt_children
    WHERE parent_agr = @iv_master
    ORDER BY agr_name.
  IF lt_children IS INITIAL.
    RETURN.
  ENDIF.

  CALL FUNCTION 'PRGN_1250_READ_AUTH_DATA'
    EXPORTING
      activity_group = iv_master
      no_texts       = 'X'
    TABLES
      auth_data      = lt_m50
    EXCEPTIONS
      OTHERS         = 1.
  IF sy-subrc <> 0 OR lt_m50 IS INITIAL.
    RETURN.
  ENDIF.
  CALL FUNCTION 'PRGN_1251_READ_FIELD_VALUES'
    EXPORTING
      activity_group = iv_master
    TABLES
      field_values   = lt_m51
    EXCEPTIONS
      OTHERS         = 1.
  IF sy-subrc <> 0.
    RETURN.
  ENDIF.

  LOOP AT lt_m50 INTO DATA(ls_ma) WHERE deleted = space AND copied <> 'I'.
    lv_sig = |{ ls_ma-object }:{ ls_ma-auth }|.
    INSERT lv_sig INTO TABLE lt_m_act.
  ENDLOOP.
  LOOP AT lt_m51 INTO DATA(ls_mf) WHERE deleted = space AND copied <> 'I'.
    lv_sig = |{ ls_mf-object }:{ ls_mf-auth }|.
    IF NOT line_exists( lt_m_act[ table_line = lv_sig ] ).
      CONTINUE.
    ENDIF.
    IF line_exists( gt_usorg_map[ field = ls_mf-field ] ).
      CONTINUE.
    ENDIF.
    lv_sig = |{ ls_mf-object }\|{ ls_mf-field }\|{ ls_mf-low }\|{ ls_mf-high }|.
    IF NOT line_exists( lt_m_sigs[ table_line = lv_sig ] ).
      INSERT lv_sig INTO TABLE lt_m_sigs.
    ENDIF.
  ENDLOOP.

  LOOP AT lt_children INTO DATA(lv_ch).
    CLEAR: lt_c50, lt_c51, lt_c_sigs, lt_c_act, lv_col, lv_msg, lv_ch_drf.

    CALL FUNCTION 'PRGN_CHECK_PROFILE_STATUS'
      EXPORTING
        activity_group = lv_ch
      IMPORTING
        message_text   = lv_msg
        led_color      = lv_col
      EXCEPTIONS
        OTHERS         = 1.
    IF sy-subrc = 0 AND lv_col <> 'GREEN'.
      lv_ch_drf = abap_true.
    ENDIF.

    IF lv_ch_drf = abap_false.
      CALL FUNCTION 'PRGN_1250_READ_AUTH_DATA'
        EXPORTING
          activity_group = lv_ch
          no_texts       = 'X'
        TABLES
          auth_data      = lt_c50
        EXCEPTIONS
          OTHERS         = 1.
      IF sy-subrc <> 0.
        lv_ch_drf = abap_true.
      ELSE.
        CALL FUNCTION 'PRGN_1251_READ_FIELD_VALUES'
          EXPORTING
            activity_group = lv_ch
          TABLES
            field_values   = lt_c51
          EXCEPTIONS
            OTHERS         = 1.
        IF sy-subrc <> 0.
          lv_ch_drf = abap_true.
        ENDIF.
      ENDIF.
    ENDIF.

    IF lv_ch_drf = abap_false.
      LOOP AT lt_c50 INTO DATA(ls_ca) WHERE deleted = space AND copied <> 'I'.
        lv_sig = |{ ls_ca-object }:{ ls_ca-auth }|.
        INSERT lv_sig INTO TABLE lt_c_act.
      ENDLOOP.
      LOOP AT lt_c51 INTO DATA(ls_cf) WHERE deleted = space AND copied <> 'I'.
        lv_sig = |{ ls_cf-object }:{ ls_cf-auth }|.
        IF NOT line_exists( lt_c_act[ table_line = lv_sig ] ).
          CONTINUE.
        ENDIF.
        IF line_exists( gt_usorg_map[ field = ls_cf-field ] ).
          CONTINUE.
        ENDIF.
        lv_sig = |{ ls_cf-object }\|{ ls_cf-field }\|{ ls_cf-low }\|{ ls_cf-high }|.
        IF NOT line_exists( lt_c_sigs[ table_line = lv_sig ] ).
          INSERT lv_sig INTO TABLE lt_c_sigs.
        ENDIF.
      ENDLOOP.

      LOOP AT lt_m_sigs INTO DATA(lv_msig).
        IF NOT line_exists( lt_c_sigs[ table_line = lv_msig ] ).
          lv_ch_drf = abap_true.
          EXIT.
        ENDIF.
      ENDLOOP.
    ENDIF.

    IF lv_ch_drf = abap_true.
      ev_drift = abap_true.
      ev_drift_roles = COND #( WHEN ev_drift_roles IS INITIAL THEN lv_ch
                               ELSE |{ ev_drift_roles }, { lv_ch }| ).
    ENDIF.
  ENDLOOP.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form snapshot_derived_manual_auths
*&---------------------------------------------------------------------*
* Captures active manual authorization instances (MODIFIED='U') on a
* Derived role prior to PRGN_RFC_CREATE_DERIVATION.
*&---------------------------------------------------------------------*
FORM snapshot_derived_manual_auths USING    iv_role     TYPE agr_name
                                   CHANGING et_man_1250 TYPE ty_t_pt1250
                                            et_man_1251 TYPE ty_t_pt1251.
  DATA: lt_1250 TYPE ty_t_pt1250,
        lt_1251 TYPE ty_t_pt1251.

  CLEAR: et_man_1250, et_man_1251.

  CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
  CALL FUNCTION 'PRGN_1250_READ_AUTH_DATA'
    EXPORTING
      activity_group = iv_role
      no_texts       = 'X'
    TABLES
      auth_data      = lt_1250
    EXCEPTIONS
      OTHERS         = 1.
  IF sy-subrc <> 0 OR lt_1250 IS INITIAL.
    RETURN.
  ENDIF.

  LOOP AT lt_1250 INTO DATA(ls_50)
    WHERE deleted = space AND copied <> 'I' AND modified = 'U'.
    APPEND ls_50 TO et_man_1250.
  ENDLOOP.
  IF et_man_1250 IS INITIAL.
    RETURN.
  ENDIF.

  CALL FUNCTION 'PRGN_1251_READ_FIELD_VALUES'
    EXPORTING
      activity_group = iv_role
    TABLES
      field_values   = lt_1251
    EXCEPTIONS
      OTHERS         = 1.
  IF sy-subrc <> 0.
    CLEAR et_man_1250.
    RETURN.
  ENDIF.

  LOOP AT et_man_1250 INTO DATA(ls_m50).
    LOOP AT lt_1251 INTO DATA(ls_51)
      WHERE object = ls_m50-object AND auth = ls_m50-auth
        AND deleted = space AND copied <> 'I'.
      APPEND ls_51 TO et_man_1251.
    ENDLOOP.
  ENDLOOP.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form restore_derived_manual_auths
*&---------------------------------------------------------------------*
* Option A / Choice 1: Master role is always the single source of truth.
* Restores Derived-only manual objects (MODIFIED='U') ONLY when OBJECT
* does NOT exist (active) in the post-derivation Master auth set.
*&---------------------------------------------------------------------*
FORM restore_derived_manual_auths USING    iv_role         TYPE agr_name
                                           it_man_1250     TYPE ty_t_pt1250
                                           it_man_1251     TYPE ty_t_pt1251
                                  CHANGING ev_restored_cnt TYPE i
                                           ev_err          TYPE string.
  DATA: lt_cur_1250    TYPE ty_t_pt1250,
        lt_cur_1251    TYPE ty_t_pt1251,
        lt_master_objs TYPE HASHED TABLE OF xuobject WITH UNIQUE KEY table_line,
        lt_used_auths  TYPE HASHED TABLE OF string WITH UNIQUE KEY table_line,
        lv_torso       TYPE c LENGTH 10,
        lv_eff_torso   TYPE c LENGTH 10,
        lv_new_auth    TYPE xuauth,
        lv_chars       TYPE c LENGTH 36 VALUE '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ',
        lv_i1          TYPE i,
        lv_i2          TYPE i,
        lv_sfx         TYPE c LENGTH 2,
        lv_key         TYPE string.

  CLEAR: ev_restored_cnt, ev_err.
  IF it_man_1250 IS INITIAL.
    RETURN.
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
    ev_err = |Enqueue failed during manual auth restore (rc={ sy-subrc })|.
    RETURN.
  ENDIF.

  CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
  CALL FUNCTION 'PRGN_1250_READ_AUTH_DATA'
    EXPORTING
      activity_group = iv_role
      no_texts       = 'X'
    TABLES
      auth_data      = lt_cur_1250
    EXCEPTIONS
      no_data_available = 1
      OTHERS            = 2.
  IF sy-subrc = 2.
    ev_err = 'PRGN_1250_READ_AUTH_DATA failed during manual auth restore'.
  ENDIF.
  IF ev_err IS INITIAL.
    CALL FUNCTION 'PRGN_1251_READ_FIELD_VALUES'
      EXPORTING
        activity_group = iv_role
      TABLES
        field_values   = lt_cur_1251
      EXCEPTIONS
        no_data_available = 1
        OTHERS            = 2.
    IF sy-subrc = 2.
      ev_err = 'PRGN_1251_READ_FIELD_VALUES failed during manual auth restore'.
    ENDIF.
  ENDIF.

  IF ev_err IS INITIAL.
    LOOP AT lt_cur_1250 INTO DATA(ls_c50).
      lv_key = |{ ls_c50-object }:{ ls_c50-auth }|.
      IF NOT line_exists( lt_used_auths[ table_line = lv_key ] ).
        INSERT lv_key INTO TABLE lt_used_auths.
      ENDIF.
      IF ls_c50-deleted = space AND ls_c50-copied <> 'I'.
        IF NOT line_exists( lt_master_objs[ table_line = ls_c50-object ] ).
          INSERT ls_c50-object INTO TABLE lt_master_objs.
        ENDIF.
        IF lv_torso IS INITIAL AND strlen( ls_c50-auth ) >= 10.
          lv_torso = ls_c50-auth(10).
        ENDIF.
      ENDIF.
    ENDLOOP.

    IF lv_torso IS INITIAL.
      SELECT SINGLE profile FROM agr_1016 INTO @DATA(lv_prf_t)
        WHERE agr_name = @iv_role.
      IF sy-subrc = 0 AND strlen( lv_prf_t ) >= 10.
        lv_torso = lv_prf_t(10).
      ENDIF.
    ENDIF.

    LOOP AT it_man_1250 INTO DATA(ls_m50).
      " Choice 1: if OBJECT exists (active) on Master, Master wins 100%
      IF line_exists( lt_master_objs[ table_line = ls_m50-object ] ).
        CONTINUE.
      ENDIF.

      lv_eff_torso = COND #( WHEN lv_torso IS NOT INITIAL THEN lv_torso ELSE ls_m50-auth(10) ).
      CLEAR lv_new_auth.
      DO 36 TIMES.
        lv_i1 = sy-index - 1.
        DO 36 TIMES.
          lv_i2 = sy-index - 1.
          lv_sfx = lv_chars+lv_i1(1) && lv_chars+lv_i2(1).
          DATA(lv_cand) = CONV xuauth( lv_eff_torso && lv_sfx ).
          lv_key = |{ ls_m50-object }:{ lv_cand }|.
          IF NOT line_exists( lt_used_auths[ table_line = lv_key ] ).
            lv_new_auth = lv_cand.
            INSERT lv_key INTO TABLE lt_used_auths.
            EXIT.
          ENDIF.
        ENDDO.
        IF lv_new_auth IS NOT INITIAL.
          EXIT.
        ENDIF.
      ENDDO.

      IF lv_new_auth IS INITIAL.
        ev_err = |No free AUTH ID slot for manual object '{ ls_m50-object }'|.
        EXIT.
      ENDIF.

      DATA(ls_add_50) = ls_m50.
      ls_add_50-auth     = lv_new_auth.
      ls_add_50-modified = 'U'.
      ls_add_50-deleted  = space.
      ls_add_50-copied   = space.
      ls_add_50-neu      = 'O'.
      APPEND ls_add_50 TO lt_cur_1250.

      LOOP AT it_man_1251 INTO DATA(ls_m51)
        WHERE object = ls_m50-object AND auth = ls_m50-auth.
        DATA(ls_add_51) = ls_m51.
        ls_add_51-auth    = lv_new_auth.
        ls_add_51-deleted = space.
        ls_add_51-copied  = space.
        ls_add_51-neu     = 'O'.
        APPEND ls_add_51 TO lt_cur_1251.
      ENDLOOP.

      ev_restored_cnt = ev_restored_cnt + 1.
    ENDLOOP.
  ENDIF.

  IF ev_err IS INITIAL AND ev_restored_cnt > 0.
    CALL FUNCTION 'PRGN_CLEAR_BUFFER'.
    CALL FUNCTION 'PRGN_1250_SAVE_AUTH_DATA'
      EXPORTING
        activity_group = iv_role
      TABLES
        auth_data      = lt_cur_1250
      EXCEPTIONS
        OTHERS         = 1.
    IF sy-subrc <> 0.
      ev_err = 'PRGN_1250_SAVE_AUTH_DATA failed during manual auth restore'.
    ENDIF.
    IF ev_err IS INITIAL.
      CALL FUNCTION 'PRGN_1251_SAVE_FIELD_VALUES'
        EXPORTING
          activity_group = iv_role
        TABLES
          field_values   = lt_cur_1251
        EXCEPTIONS
          OTHERS         = 1.
      IF sy-subrc <> 0.
        ev_err = 'PRGN_1251_SAVE_FIELD_VALUES failed during manual auth restore'.
      ENDIF.
    ENDIF.
    IF ev_err IS INITIAL.
      CALL FUNCTION 'PRGN_SET_ACTGROUP_TIMESTAMP'
        EXPORTING
          activity_group = iv_role
          no_commit      = 'X'
        EXCEPTIONS
          OTHERS         = 0.
      CALL FUNCTION 'PRGN_UPDATE_DATABASE'
        EXCEPTIONS
          OTHERS = 1.
      IF sy-subrc <> 0.
        ev_err = 'PRGN_UPDATE_DATABASE failed during manual auth restore'.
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
    EXPORTING
      activity_group = iv_role
    EXCEPTIONS
      OTHERS         = 0.
ENDFORM.

*&---------------------------------------------------------------------*
*& Form fill_all_open_auth_fields
*&---------------------------------------------------------------------*
* Safety net for p_star='X': fills ALL remaining open non-org fields
* (incl. Manual 'U' & critical fields skipped by LSUPRNF31) with '*',
* plus missing TOBJ fields, checking S_USER_TCD / S_USER_VAL '*'.
* Keeps S_RFCACL RFC_SYSID/RFC_CLIENT/RFC_USER exemption.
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

  DATA: lt_50      TYPE ty_t_pt1250,
        lt_51      TYPE ty_t_pt1251,
        lt_c51     TYPE ty_t_pt1251,
        lt_act     TYPE HASHED TABLE OF ty_fn_oa  WITH UNIQUE KEY object auth,
        lt_mod     TYPE HASHED TABLE OF ty_fn_oa  WITH UNIQUE KEY object auth,
        lt_mnt     TYPE HASHED TABLE OF ty_fn_oaf WITH UNIQUE KEY object auth field,
        lt_fil     TYPE HASHED TABLE OF ty_fn_oaf WITH UNIQUE KEY object auth field,
        lt_tf      TYPE STANDARD TABLE OF xufield,
        lv_mod50   TYPE abap_bool.

  CLEAR: ev_changed, ev_err.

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
