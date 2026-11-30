# 🏛️ SAP Standard APIs & Function Modules Catalog

> **Repository Standard**: 100% BAPI & SAP Standard Function Module Architecture  
> **Direct Database Updates**: **STRICTLY PROHIBITED** (`UPDATE`, `DELETE FROM`, `MODIFY` on SAP tables)

This document serves as the central reference catalog of all SAP standard BAPIs and Function Modules employed across the ABAP utilities in this repository (`Z_ROLE_*`, `Z_USER_*`, `Z_AUTH_*`).

---

## 📑 Table of Contents

1. [Architectural Rationale](#1-architectural-rationale)
2. [Role Administration & Locking APIs (PFCG)](#2-role-administration--locking-apis-pfcg)
   - [`PRGN_RFC_CREATE_ACTIVITY_GROUP`](#prgn_rfc_create_activity_group)
   - [`PRGN_RFC_CREATE_AGR_MULTIPLE`](#prgn_rfc_create_agr_multiple)
   - [`PRGN_RFC_CHANGE_TEXTS`](#prgn_rfc_change_texts)
   - [`PRGN_STRU_LOAD_NODES` & `PRGN_STRU_SAVE_NODES`](#prgn_stru_load_nodes--prgn_stru_save_nodes)
   - [`PRGN_RFC_CREATE_DERIVATION`](#prgn_rfc_create_derivation)
   - [`PRGN_RFC_DELETE_DERIVATION`](#prgn_rfc_delete_derivation)
   - [`PRGN_RFC_ADD_AGRS_TO_COLL_AGR` & `PRGN_RFC_DEL_AGRS_IN_COLL_AGR`](#prgn_rfc_add_agrs_to_coll_agr--prgn_rfc_del_agrs_in_coll_agr)
   - [`PRGN_ACTIVITY_GROUP_ENQUEUE` & `PRGN_ACTIVITY_GROUP_DEQUEUE`](#prgn_activity_group_enqueue--prgn_activity_group_dequeue)
   - [`PRGN_GET_COLLECTIVE_AGR_FLAG`](#prgn_get_collective_agr_flag)
   - [`PRGN_SET_ACTGROUP_TIMESTAMP`](#prgn_set_actgroup_timestamp)
3. [Authorization Data & Org Levels APIs](#3-authorization-data--org-levels-apis)
   - [`PRGN_1250_READ_AUTH_DATA` & `PRGN_1250_SAVE_AUTH_DATA`](#prgn_1250_read_auth_data--prgn_1250_save_auth_data)
   - [`PRGN_1251_READ_FIELD_VALUES` & `PRGN_1251_SAVE_FIELD_VALUES`](#prgn_1251_read_field_values--prgn_1251_save_field_values)
   - [`PRGN_1252_READ_ORG_LEVELS` & `PRGN_1252_SAVE_ORG_LEVELS`](#prgn_1252_read_org_levels--prgn_1252_save_org_levels)
   - [`PRGN_CLEAR_BUFFER`](#prgn_clear_buffer)
   - [`PRGN_UPDATE_DATABASE`](#prgn_update_database)
4. [Profile Compilation & Diagnostics APIs](#4-profile-compilation--diagnostics-apis)
   - [`SUPRN_DARK_MANIPULATE_PROFILE`](#suprn_dark_manipulate_profile)
   - [`PRGN_AUTO_GENERATE_PROFILE_NEW`](#prgn_auto_generate_profile_new)
   - [`PRGN_CHECK_PROFILE_STATUS`](#prgn_check_profile_status)
   - [`SUSR_USER_SU53_READ`](#susr_user_su53_read)
5. [User Administration APIs (SU01)](#5-user-administration-apis-su01)
   - [`BAPI_USER_CREATE1` & `BAPI_USER_CHANGE`](#bapi_user_create1--bapi_user_change)
   - [`BAPI_USER_GET_DETAIL`](#bapi_user_get_detail)
   - [`BAPI_USER_UNLOCK`](#bapi_user_unlock)
   - [`BAPI_USER_ACTGROUPS_ASSIGN`](#bapi_user_actgroups_assign)
   - [`SUSR_GENERATE_PASSWORD`](#susr_generate_password)
   - [`BAPI_TRANSACTION_COMMIT` & `BAPI_TRANSACTION_ROLLBACK`](#bapi_transaction_commit--bapi_transaction_rollback)
6. [Summary Usage Matrix across Programs](#6-summary-usage-matrix-across-programs)

---

## 1. Architectural Rationale

Direct database manipulation (`UPDATE`, `MODIFY`, `DELETE FROM`, `INSERT INTO`) on standard SAP security tables (`AGR_DEFINE`, `AGR_TEXTS`, `AGR_1250`, `AGR_1251`, `AGR_1252`, `USR02`, etc.) violates enterprise SAP development standards:

1. **Locking & Concurrency**: Direct updates do not respect SAP Enqueue Locks (`E_AGR_DEFINE`), risking severe deadlock and inconsistent data when administrators use `PFCG` or `SU01`.
2. **Audit Trails & Change Documents**: Standard SAP FMs automatically write change logs via `PRGN_CHANGEDOCUMENT_WRITE` and `S_USER_CHG`. Direct updates leave no change history, violating SOX, ISO 27001, and corporate internal audit compliance.
3. **PFCG Buffer Synchronization**: Role buffers, org level distributions, timestamp flags (`AGR_FLAGS`), and profile compilation pointers require atomic updates that only standard PFCG engines provide.
4. **Transport Request Recording**: Standard FMs integrate with the SAP Transport Organizer (`TRKORR`), ensuring clean transport into QA and Production environments.

---

## 2. Role Administration & Locking APIs (PFCG)

### `PRGN_RFC_CREATE_ACTIVITY_GROUP`
- **Function Group**: `PRGN_CATT`
- **Purpose**: Creates a single role with menu hierarchy nodes, texts, initial SU24 authorizations, and optional profile generation.
- **Used in**: `Z_ROLE_01_CREATE_MASTER`.

### `PRGN_RFC_CREATE_AGR_MULTIPLE`
- **Function Group**: `PRGN_CATT`
- **Purpose**: Creates single or composite role shells in SAP PFCG (supports `parent_role` for derived roles).
- **Used in**: `Z_ROLE_01_CREATE_MASTER`, `Z_ROLE_02_CREATE_DERIVE`, `Z_ROLE_04_CREATE_COMPOSITE`.
- **Signature**:
  ```abap
  CALL FUNCTION 'PRGN_RFC_CREATE_AGR_MULTIPLE'
    EXPORTING
      activity_group      = lv_role_name
      activity_group_text = lv_role_desc
      collective_agr      = ' '          " 'X' for Composite, ' ' for Single
      parent_role         = lv_master    " Optional for Derived Role
      no_dialog           = 'X'
    TABLES
      return              = lt_bapiret
    EXCEPTIONS
      OTHERS              = 1.
  ```

### `PRGN_RFC_CHANGE_TEXTS`
- **Function Group**: `PRGN_CATT`
- **Purpose**: Updates role description and cleans automatic boilerplate comments.
- **Replaces**: `UPDATE agr_texts` & `DELETE FROM agr_texts`.
- **Used in**: `Z_ROLE_01_CREATE_MASTER`, `Z_ROLE_02_CREATE_DERIVE`, `Z_ROLE_04_CREATE_COMPOSITE`.
- **Signature**:
  ```abap
  DATA: lt_texts TYPE STANDARD TABLE OF agr_texts,
        lt_ret   TYPE bapiret2_t.
  APPEND VALUE agr_texts(
    spras = sy-langu
    line  = '00000'
    text  = lv_role_desc
  ) TO lt_texts.

  CALL FUNCTION 'PRGN_RFC_CHANGE_TEXTS'
    EXPORTING
      activity_group = lv_role_name
      no_dialog      = 'X'
    TABLES
      texts          = lt_texts
      return         = lt_ret
    EXCEPTIONS
      OTHERS         = 6.
  ```

### `PRGN_STRU_LOAD_NODES` & `PRGN_STRU_SAVE_NODES`
- **Function Group**: `PRGN_STRUCTURE`
- **Purpose**: Reads and persists hierarchical role menu nodes (`AGR_SHIER` / `AGR_SHIERT`) for TCode and folder synchronization.
- **Used in**: `Z_ROLE_01_CREATE_MASTER`, `Z_AUTH_SU53_ANALYZER`.

### `PRGN_RFC_CREATE_DERIVATION`
- **Function Group**: `PRGN_CATT`
- **Purpose**: Links a derived role to its master role, copies authorizations, and adjusts org levels.
- **Used in**: `Z_ROLE_01_CREATE_MASTER`, `Z_ROLE_02_CREATE_DERIVE`.
- **Signature**:
  ```abap
  CALL FUNCTION 'PRGN_RFC_CREATE_DERIVATION'
    EXPORTING
      role            = lv_derived_role
      parent_role     = lv_master_role
      adjust_auths    = 'X'
      profile_gen     = space
      no_dialog       = 'X'
    IMPORTING
      new_request     = lv_new_req
      derivation_ok   = lv_drv_ok
      adjust_auths_ok = lv_adj_ok
      profile_gen_ok  = lv_prf_ok
    TABLES
      return          = lt_bapiret
    EXCEPTIONS
      error_message   = 98
      OTHERS          = 99.
  ```

### `PRGN_RFC_DELETE_DERIVATION`
- **Function Group**: `PRGN_CATT`
- **Purpose**: Removes an existing inheritance derivation link (`PARENT_AGR`) prior to reparenting or rollback reversion of a derived role.
- **Replaces**: Direct `UPDATE agr_define SET parent_agr = ...`.
- **Used in**: `Z_ROLE_02_CREATE_DERIVE`.

### `PRGN_RFC_ADD_AGRS_TO_COLL_AGR` & `PRGN_RFC_DEL_AGRS_IN_COLL_AGR`
- **Function Group**: `PRGN_CATT`
- **Purpose**: Assigns or removes single role memberships on a composite role cleanly with change documents.
- **Used in**: `Z_ROLE_04_CREATE_COMPOSITE`.

### `PRGN_ACTIVITY_GROUP_ENQUEUE` & `PRGN_ACTIVITY_GROUP_DEQUEUE`
- **Function Group**: `PRGN_AUTH`
- **Purpose**: Enqueues and dequeues roles around `PRGN_*` structure reads and writes (always dequeued prior to `SUPRN_DARK_MANIPULATE_PROFILE`).
- **Used in**: `Z_ROLE_01_CREATE_MASTER`, `Z_ROLE_02_CREATE_DERIVE`, `Z_ROLE_03A_UPDATE_ORG`, `Z_ROLE_03B_UPDATE_OBJECT`, `Z_ROLE_03C_UPDATE_ACTIVITY`, `Z_ROLE_04_CREATE_COMPOSITE`, `Z_AUTH_SU53_ANALYZER`.

### `PRGN_GET_COLLECTIVE_AGR_FLAG`
- **Function Group**: `SMTR_NAVIGATION_MODULES`
- **Purpose**: Determines whether an `AGR_NAME` is a composite role (`COLLECTIVE_AGR_FLAG = 'X'`).
- **Used in**: `Z_AUTH_SU53_ANALYZER`.

### `PRGN_SET_ACTGROUP_TIMESTAMP`
- **Function Group**: `PRGN_TIMESTAMPS`
- **Purpose**: Updates role timestamp in `AGR_FLAGS` and marks authorization profiles for regeneration.
- **Used in**: `Z_ROLE_01_CREATE_MASTER`, `Z_ROLE_02_CREATE_DERIVE`, `Z_ROLE_03A_UPDATE_ORG`, `Z_ROLE_03B_UPDATE_OBJECT`, `Z_ROLE_03C_UPDATE_ACTIVITY`, `Z_ROLE_04_CREATE_COMPOSITE`, `Z_AUTH_SU53_ANALYZER`.

---

## 3. Authorization Data & Org Levels APIs

### `PRGN_1250_READ_AUTH_DATA` & `PRGN_1250_SAVE_AUTH_DATA`
- **Function Group**: `PRGN`
- **Purpose**: Reads and maintains authorization instances (`AGR_1250`).
- **Used in**: `Z_ROLE_01_CREATE_MASTER`, `Z_ROLE_02_CREATE_DERIVE`, `Z_ROLE_03A_UPDATE_ORG`, `Z_ROLE_03B_UPDATE_OBJECT`, `Z_ROLE_03C_UPDATE_ACTIVITY`, `Z_AUTH_SU53_ANALYZER`.

### `PRGN_1251_READ_FIELD_VALUES` & `PRGN_1251_SAVE_FIELD_VALUES`
- **Function Group**: `PRGN`
- **Purpose**: Reads and updates authorization fields (`AGR_1251`) in role memory buffer.
- **Replaces**: `UPDATE agr_1251`.
- **Used in**: `Z_ROLE_01_CREATE_MASTER`, `Z_ROLE_02_CREATE_DERIVE`, `Z_ROLE_03A_UPDATE_ORG`, `Z_ROLE_03B_UPDATE_OBJECT`, `Z_ROLE_03C_UPDATE_ACTIVITY`, `Z_AUTH_SU53_ANALYZER`.

### `PRGN_1252_READ_ORG_LEVELS` & `PRGN_1252_SAVE_ORG_LEVELS`
- **Function Group**: `PRGN`
- **Purpose**: Reads and updates organizational levels (`AGR_1252`).
- **Replaces**: `UPDATE agr_1252`.
- **Used in**: `Z_ROLE_01_CREATE_MASTER`, `Z_ROLE_02_CREATE_DERIVE`, `Z_ROLE_03A_UPDATE_ORG`, `Z_AUTH_SU53_ANALYZER`.

### `PRGN_CLEAR_BUFFER`
- **Function Group**: `PRGN`
- **Purpose**: Clears internal `SAPLPRGN` global memory tables before buffer writes and after rollbacks.
- **Used in**: `Z_ROLE_01_CREATE_MASTER`, `Z_ROLE_02_CREATE_DERIVE`, `Z_ROLE_03A_UPDATE_ORG`, `Z_ROLE_03B_UPDATE_OBJECT`, `Z_ROLE_03C_UPDATE_ACTIVITY`, `Z_ROLE_04_CREATE_COMPOSITE`, `Z_AUTH_SU53_ANALYZER`.

### `PRGN_UPDATE_DATABASE`
- **Function Group**: `PRGN`
- **Purpose**: Writes buffered PFCG changes (`1250`, `1251`, `1252`) to the physical database with complete integrity checks and change documents. Must be followed by `COMMIT WORK AND WAIT`.
- **Used in**: `Z_ROLE_01_CREATE_MASTER`, `Z_ROLE_02_CREATE_DERIVE`, `Z_ROLE_03A_UPDATE_ORG`, `Z_ROLE_03B_UPDATE_OBJECT`, `Z_ROLE_03C_UPDATE_ACTIVITY`, `Z_AUTH_SU53_ANALYZER`.

---

## 4. Profile Compilation & Diagnostics APIs

### `SUPRN_DARK_MANIPULATE_PROFILE`
- **Function Group**: `SUPRN`
- **Purpose**: Compiles authorization data into SAP user profiles in background (dark) mode.
- **Used in**: `Z_ROLE_01_CREATE_MASTER`, `Z_ROLE_02_CREATE_DERIVE`, `Z_ROLE_03A_UPDATE_ORG`, `Z_ROLE_03B_UPDATE_OBJECT`, `Z_ROLE_03C_UPDATE_ACTIVITY`, `Z_AUTH_SU53_ANALYZER`.

### `PRGN_AUTO_GENERATE_PROFILE_NEW`
- **Function Group**: `PRGN_CATT`
- **Purpose**: Non-auth technical fallback profile compilation engine following `SUPRN_DARK_MANIPULATE_PROFILE`.
- **Used in**: `Z_AUTH_SU53_ANALYZER`.

### `PRGN_CHECK_PROFILE_STATUS`
- **Function Group**: `PRGN`
- **Purpose**: Evaluates whether a role's profile status LED is `GREEN`, `YELLOW`, or `RED`, along with `recommended_action` and `no_authorization_data`.
- **Used in**: `Z_ROLE_01_CREATE_MASTER`, `Z_ROLE_03A_UPDATE_ORG`, `Z_ROLE_03B_UPDATE_OBJECT`, `Z_ROLE_03C_UPDATE_ACTIVITY`, `Z_AUTH_SU53_ANALYZER`.

### `SUSR_USER_SU53_READ`
- **Function Group**: `SUSR_USER_SU53`
- **Purpose**: Retrieves failed authorization check history from the SAP kernel SU53 buffer for interactive analysis.
- **Used in**: `Z_AUTH_SU53_ANALYZER`.

---

## 5. User Administration APIs (SU01)

### `BAPI_USER_CREATE1` & `BAPI_USER_CHANGE`
- **Function Group**: `SU_USER`
- **Purpose**: Creates or updates SAP user accounts, address data, logon data, and defaults.
- **Used in**: `Z_USER_01_CREATE` (`BAPI_USER_CREATE1` & `BAPI_USER_CHANGE`), `ZCL_SSPR_HTTP_HANDLER` (`BAPI_USER_CHANGE`).

### `BAPI_USER_GET_DETAIL`
- **Function Group**: `SU_USER`
- **Purpose**: Reads detailed user account status, address, locked state (`BAPISLOCKD`), and email address.
- **Used in**: `Z_USER_01_CREATE`, `ZCL_SSPR_HTTP_HANDLER`.

### `BAPI_USER_UNLOCK`
- **Function Group**: `SU_USER`
- **Purpose**: Unlocks a locked SAP user account (clearing wrong logon attempts or administrative locks).
- **Used in**: `ZCL_SSPR_HTTP_HANDLER`.

### `BAPI_USER_ACTGROUPS_ASSIGN`
- **Function Group**: `SU_USER`
- **Purpose**: Assigns or modifies roles assigned to a user account.
- **Used in**: `Z_USER_02_ASSIGN_ROLE`.

### `SUSR_GENERATE_PASSWORD`
- **Function Group**: `SUSO`
- **Purpose**: Generates a secure, random initial password matching SAP security policy constraints.
- **Used in**: `Z_USER_01_CREATE`.

### `BAPI_TRANSACTION_COMMIT` & `BAPI_TRANSACTION_ROLLBACK`
- **Function Group**: `BAPT`
- **Purpose**: Standard transactional commit and rollback for BAPI calls.
- **Used in**: `Z_USER_01_CREATE`, `Z_USER_02_ASSIGN_ROLE`, `ZCL_SSPR_HTTP_HANDLER`.

---

## 6. Summary Usage Matrix across Programs

| Standard API / BAPI | Group | 01 Master | 02 Derive | 03A Org | 03B Obj | 03C Actvt | 04 Comp | User 01 | User 02 | SSPR HTTP | SU53 |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `BAPI_USER_CREATE1` / `CHANGE` | `SU_USER` | | | | | | | ✅ | | ✅ | |
| `BAPI_USER_GET_DETAIL` | `SU_USER` | | | | | | | ✅ | | ✅ | |
| `BAPI_USER_UNLOCK` | `SU_USER` | | | | | | | | | ✅ | |
| `BAPI_USER_ACTGROUPS_ASSIGN` | `SU_USER` | | | | | | | | ✅ | | |
| `SUSR_GENERATE_PASSWORD` | `SUSO` | | | | | | | ✅ | | | |
| `BAPI_TRANSACTION_COMMIT` / `ROLLBACK` | `BAPT` | | | | | | | ✅ | ✅ | ✅ | |
| `PRGN_RFC_CREATE_ACTIVITY_GROUP` | `PRGN_CATT` | ✅ | | | | | | | | | |
| `PRGN_RFC_CREATE_AGR_MULTIPLE` | `PRGN_CATT` | ✅ | ✅ | | | | ✅ | | | | |
| `PRGN_RFC_CHANGE_TEXTS` | `PRGN_CATT` | ✅ | ✅ | | | | ✅ | | | | |
| `PRGN_STRU_LOAD_NODES` / `SAVE_NODES` | `PRGN_STRUCTURE` | ✅ | | | | | | | | | ✅ |
| `PRGN_RFC_CREATE_DERIVATION` | `PRGN_CATT` | ✅ | ✅ | | | | | | | | |
| `PRGN_RFC_DELETE_DERIVATION` | `PRGN_CATT` | | ✅ | | | | | | | | |
| `PRGN_RFC_ADD_AGRS_TO_COLL_AGR` / `DEL` | `PRGN_CATT` | | | | | | ✅ | | | | |
| `PRGN_ACTIVITY_GROUP_ENQUEUE` / `DEQUEUE` | `PRGN_AUTH` | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | | | | ✅ |
| `PRGN_GET_COLLECTIVE_AGR_FLAG` | `SMTR_NAVIGATION_MODULES` | | | | | | | | | | ✅ |
| `PRGN_1250_READ` / `SAVE` | `PRGN` | ✅ | ✅ | ✅ | ✅ | ✅ | | | | | ✅ |
| `PRGN_1251_READ` / `SAVE` | `PRGN` | ✅ | ✅ | ✅ | ✅ | ✅ | | | | | ✅ |
| `PRGN_1252_READ` / `SAVE` | `PRGN` | ✅ | ✅ | ✅ | | | | | | | ✅ |
| `PRGN_CLEAR_BUFFER` | `PRGN` | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | | | | ✅ |
| `PRGN_UPDATE_DATABASE` | `PRGN` | ✅ | ✅ | ✅ | ✅ | ✅ | | | | | ✅ |
| `SUPRN_DARK_MANIPULATE_PROFILE` | `SUPRN` | ✅ | ✅ | ✅ | ✅ | ✅ | | | | | ✅ |
| `PRGN_AUTO_GENERATE_PROFILE_NEW` | `PRGN_CATT` | | | | | | | | | | ✅ |
| `PRGN_CHECK_PROFILE_STATUS` | `PRGN` | ✅ | | ✅ | ✅ | ✅ | | | | | ✅ |
| `PRGN_SET_ACTGROUP_TIMESTAMP` | `PRGN_TIMESTAMPS` | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | | | | ✅ |
| `SUSR_USER_SU53_READ` | `SUSR_USER_SU53` | | | | | | | | | | ✅ |
