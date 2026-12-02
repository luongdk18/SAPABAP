---
name: sap-security-api-guidelines
description: >-
  Standard guidelines, function module mapping, and coding patterns for SAP Security,
  User Administration, and Role/Profile Maintenance in ABAP. Activate this skill whenever
  authoring, updating, or debugging ABAP code that interacts with SAP roles (PFCG),
  authorization objects, org levels, user accounts, or role assignments to strictly
  prohibit direct database modifications and enforce 100% standard SAP BAPI/FM compliance.
---

# SAP Security & PFCG API Guidelines

This skill provides certified patterns, Function Module signatures, and best practices for developing ABAP utilities in SAP Security and Basis administration.

---

## 🚫 Cardinal Rule: No Direct Table Updates

Never write OpenSQL `UPDATE`, `INSERT INTO`, `DELETE FROM`, or `MODIFY` against standard SAP security and user tables (`AGR_*`, `USR*`, `ADR*`). Direct updates cause data inconsistency, bypass enqueue locks, skip audit change documents, and fail SAP security audits.

---

## 📚 Standard Function Modules & Code Patterns

### 1. Role Text & Description Maintenance
- **FM**: `PRGN_RFC_CHANGE_TEXTS`
- **Replaces**: `UPDATE agr_texts`, `DELETE FROM agr_texts`
- **Behavior**: Sets role description on `line = '00000'`, writes change documents (`PRGN_CHANGEDOCUMENT_WRITE`), and automatically strips obsolete comments (`line > '00000'`).

```abap
DATA: lt_texts TYPE STANDARD TABLE OF agr_texts,
      lt_ret   TYPE STANDARD TABLE OF bapiret2.
CLEAR: lt_texts, lt_ret.
APPEND VALUE agr_texts(
  spras = sy-langu
  line  = '00000'
  text  = iv_role_desc
) TO lt_texts.

CALL FUNCTION 'PRGN_RFC_CHANGE_TEXTS'
  EXPORTING
    activity_group = iv_agr_name
    no_dialog      = 'X'
  TABLES
    texts          = lt_texts
    return         = lt_ret
  EXCEPTIONS
    OTHERS         = 1.
```

---

### 2. Authorization Objects & Fields Maintenance
- **FMs**: `PRGN_1251_READ_FIELD_VALUES` & `PRGN_1251_SAVE_FIELD_VALUES`
- **Replaces**: `UPDATE agr_1251`, `MODIFY agr_1251`

```abap
DATA: lt_pt1251 TYPE STANDARD TABLE OF pt1251.

" 1. Read existing field values
CALL FUNCTION 'PRGN_1251_READ_FIELD_VALUES'
  EXPORTING
    activity_group    = iv_agr_name
  TABLES
    field_values      = lt_pt1251
  EXCEPTIONS
    no_data_available = 1
    OTHERS            = 2.

" 2. Modify values in memory
LOOP AT lt_pt1251 ASSIGNING FIELD-SYMBOL(<ls_fld>)
  WHERE object = iv_object AND field = iv_field.
  <ls_fld>-low      = iv_val_low.
  <ls_fld>-high     = iv_val_high.
  <ls_fld>-modified = 'U'.
ENDLOOP.

" 3. Save via standard PFCG FM
CALL FUNCTION 'PRGN_1251_SAVE_FIELD_VALUES'
  EXPORTING
    activity_group = iv_agr_name
  TABLES
    field_values   = lt_pt1251.

CALL FUNCTION 'PRGN_UPDATE_DATABASE'.
COMMIT WORK AND WAIT.
```

---

### 3. Organizational Levels Maintenance
- **FMs**: `PRGN_1252_READ_ORG_LEVELS` & `PRGN_1252_SAVE_ORG_LEVELS`
- **Replaces**: `UPDATE agr_1252`

```abap
DATA: lt_pt1252 TYPE STANDARD TABLE OF pt1252.

" 1. Read existing org levels
CALL FUNCTION 'PRGN_1252_READ_ORG_LEVELS'
  EXPORTING
    activity_group    = iv_agr_name
  TABLES
    org_levels        = lt_pt1252
  EXCEPTIONS
    no_data_available = 1
    OTHERS            = 2.

" 2. Maintain org values
LOOP AT lt_pt1252 ASSIGNING FIELD-SYMBOL(<ls_org>)
  WHERE varbl = iv_varbl.
  <ls_org>-low  = iv_val_low.
  <ls_org>-high = iv_val_high.
ENDLOOP.

" 3. Save via standard FM
CALL FUNCTION 'PRGN_1252_SAVE_ORG_LEVELS'
  EXPORTING
    activity_group = iv_agr_name
  TABLES
    org_levels     = lt_pt1252.

CALL FUNCTION 'PRGN_UPDATE_DATABASE'.
COMMIT WORK AND WAIT.
```

---

### 4. Role Hierarchy & Derivation
- **FMs**: `PRGN_RFC_CREATE_DERIVATION`, `PRGN_RFC_DELETE_DERIVATION`
- **Replaces**: `UPDATE agr_define SET parent_agr = ...`

```abap
" Remove existing parent derivation before reparenting (if needed)
CALL FUNCTION 'PRGN_RFC_DELETE_DERIVATION'
  EXPORTING
    role      = lv_derived_role
    no_dialog = 'X'
  TABLES
    return    = lt_bapiret
  EXCEPTIONS
    OTHERS    = 1.

" Inherit authorizations and establish parent link
CALL FUNCTION 'PRGN_RFC_CREATE_DERIVATION'
  EXPORTING
    role            = lv_derived_role
    parent_role     = lv_master_role
    adjust_auths    = 'X'
    profile_gen     = space
    no_dialog       = 'X'
  IMPORTING
    derivation_ok   = lv_drv_ok
    adjust_auths_ok = lv_adj_ok
  TABLES
    return          = lt_bapiret
  EXCEPTIONS
    OTHERS          = 1.
```

---

### 5. SU24 Merge & Profile Compilation / Generation
- **FMs**: `SUPRN_AUTH_DATA_IN_EXP_MODE` (for SU24 merge `'M'`, avoiding SAP `LSUPRNF25` `check_state_save` stale `t_au_fld` false `rc = 6` bug in `SUPRN_DARK_MANIPULATE_PROFILE`), `SUPRN_DARK_MANIPULATE_PROFILE` (for `*` filling & profile compile with `rebuild_auth_data = space`).

```abap
" Wrap SUPRN_DARK_MANIPULATE_PROFILE with ENQUEUE (chk_setting = space) / DEQUEUE
" (matching SAP standard PRGN_AUTO_GENERATE_PROFILE_NEW; see AGENTS.md §3.1)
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
IF sy-subrc = 0.
  CALL FUNCTION 'SUPRN_DARK_MANIPULATE_PROFILE'
    EXPORTING
      activity_group        = iv_agr_name
      fill_orgs_with_star   = space
      fill_fields_with_star = p_star
      no_dialog             = 'X'
      rebuild_auth_data     = space
      generate_profile      = 'X'
    IMPORTING
      return                = lt_bapiret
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
  IF sy-subrc = 0.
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
ENDIF.

" Check profile compilation status
DATA: lv_color TYPE char10,
      lv_msg   TYPE c LENGTH 255.
CALL FUNCTION 'PRGN_CHECK_PROFILE_STATUS'
  EXPORTING
    activity_group = iv_agr_name
  IMPORTING
    message_text   = lv_msg
    led_color      = lv_color.
```

---

### 6. User Master & Role Assignments
- **BAPIs**: `BAPI_USER_CREATE1`, `BAPI_USER_CHANGE`, `BAPI_USER_ACTGROUPS_ASSIGN`
- **Password Generation**: `SUSR_GENERATE_PASSWORD`

```abap
" Dynamic password generation
DATA: lv_gen_pwd TYPE bapipwd-bapipwd.
CALL FUNCTION 'SUSR_GENERATE_PASSWORD'
  IMPORTING
    password        = lv_gen_pwd
  EXCEPTIONS
    generator_error = 1
    OTHERS          = 2.

" Role Assignment
CALL FUNCTION 'BAPI_USER_ACTGROUPS_ASSIGN'
  EXPORTING
    username  = iv_bapi_user
  TABLES
    activitygroups = lt_roles_to_assign
    return         = lt_bapiret.

CALL FUNCTION 'BAPI_TRANSACTION_COMMIT'
  EXPORTING
    wait = 'X'.
```
