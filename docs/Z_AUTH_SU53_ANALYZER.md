# 🛡️ Z_AUTH_SU53_ANALYZER: SU53 Authorization Analyzer & Remediation Cockpit

> **Source Code**: [`src/z_auth_su53_analyzer.prog.abap`](../src/z_auth_su53_analyzer.prog.abap)  
> **Transaction Code**: `ZAT`  
> **End-User Guide**: [📘 User Guide (MD)](./Z_AUTH_SU53_ANALYZER_USER_GUIDE_EN.md) \| [📄 PDF Guide](./Z_AUTH_SU53_ANALYZER_USER_GUIDE_EN.pdf)  
> **Repository**: [https://github.com/luongdk18/SAPABAP](https://github.com/luongdk18/SAPABAP)

Interactive dual-grid operational cockpit for SAP Security Administrators. Automates SU53 failure extraction, evaluates coverage across user single roles, and injects missing objects into PFCG roles with 100% mandatory `TOBJ` field completeness and background profile regeneration.

---

## 📌 Dual-Grid Cockpit Architecture

```
┌────────────────────────────────────────────────────────────────────────────────────────────────────────────────┐
│ TOP DOCKING CONTAINER (cl_gui_docking_container): SINGLE ROLES & LEADING ROLES LIST                            │
│ [Add to Role]  [Select All]  [Deselect All]  [Refresh from SU53]                                               │
├────┬──────┬──────────────────┬──────────────────────┬──────────────────────────┬───────────────┬───────────────┤
│Opt │Locked│ Assigned Role    │ Role Description     │ Leading Role             │Composite Role │ Valid From    │
├────┼──────┼──────────────────┼──────────────────────┼──────────────────────────┼───────────────┼───────────────┤
│🔘  │ @06@ │ Z_FI_PERIOD_1000 │ GL Period - CC 1000  │ Z_FI_PERIOD_CONTROL      │               │ 01.01.2026    │
│⚪  │ @07@ │ Z_MM_PO_MAIN_1000│ Purchasing Ops 1000  │ Z_MM_PO_MAIN             │               │ 01.01.2026    │
│⚪  │ @07@ │ Z_BC_COMMON      │ Common Baseline Role │                          │               │ 01.01.2026    │
└────┴──────┴──────────────────┴──────────────────────┴──────────────────────────┴───────────────┴───────────────┘
                                  ▼
┌────────────────────────────────────────────────────────────────────────────────────────────────────────────────┐
│ BOTTOM FULLSCREEN GRID: MISSING AUTHORIZATIONS & TCODES (SU53 BUFFER)                                          │
├────┬──────┬──────┬──────────┬──────────────────────┬──┬────────┬────────┬───────────────────────────┬──────────┤
│Sel │Status│TCode │Object    │Object Description    │RC│Field 1 │Value 1 │Values in Selected Role    │Trace Time│
├────┼──────┼──────┼──────────┼──────────────────────┼──┼────────┼────────┼───────────────────────────┼──────────┤
│ ☑  │ @0A@ │FB01  │F_BKPF_BUK│Accounting Document   │ 4│ACTVT   │01      │ACTVT: 03 | BUKRS: 1000    │10:15:00  │
│ ☐  │ @08@ │FS00  │S_TCODE   │Transaction Code      │ 4│TCD     │FS00    │TCD: FB03                  │10:14:12  │
└────┴──────┴──────┴──────────┴──────────────────────┴──┴────────┴────────┴───────────────────────────┴──────────┘
```
*(Top grid also displays `Valid To`; bottom grid also displays `Field 2..3`, `Value 2..3`, and `Trace Timestamp`.)*

---

## ⚙️ Key Technical Features

1. **Multi-Failure SU53 History**: Aggregates all failure records from the past 3 hours via `SUSR_USER_SU53_READ`, unlike standard `SU53` which shows only the single last failed check.
2. **Real-Time Role Coverage Check**: Dynamically cross-references missing checks against user Single Roles (`AGR_USERS` ➔ `AGR_1251`), marking satisfied checks with `@08@ [OK]` and missing checks with `@0A@ [ERR]`. Composite Roles are always excluded (`PRGN_GET_COLLECTIVE_AGR_FLAG`).
3. **Leading Role Target & Selective Derivation**: If the selected role is a **Derived Role** (`PARENT_AGR` is present), ZAT automatically updates the **Leading Role (Master Role)** and propagates **ONLY the newly added object(s)** down to its child derived roles. All existing authorizations, decoupled `'G'/'M'/'U'` custom overrides, and existing *maintained* organizational levels (`AGR_1252`) remain intact, while unmaintained org levels default to `'*'` when `p_star = 'X'` (after SAP standard `S_USER_VAL` `OBJECT = '$ORGVALUE$'` `'*'` checks, excluding critical `$RFC_*` variables).
4. **100% Default Field Pass from `TOBJ` & Open Auto-Fill (`p_star = 'X'`)**: When adding an authorization object, all mandatory default fields defined in table `TOBJ` are populated. When `p_star = 'X'` (Default), unchecked DUMMY non-org fields and open fields fill with `'*'` (with upfront `S_USER_VAL '*'` checks) instead of explicit blank `''` (`gc_blank_val`) / empty fields, eliminating Yellow Triangles in PFCG.
5. **Cartesian-Safe Instance Matching & `$VARBL` Binding Protection**: Evaluates multi-instance `AUTH` coverage cleanly without over-broadening existing authorizations, preserves `MODIFIED = 'S'` on `$VARBL` fields in `AGR_1251`, and protects decoupled `'G'/'M'/'U'` concrete overrides.
6. **Forced GREEN Profile Regeneration & Status Recovery**: Automatically compiles authorization profiles in dark mode (`SUPRN_DARK_MANIPULATE_PROFILE`), checks resulting profile LED status via `PRGN_CHECK_PROFILE_STATUS`, and recovers non-GREEN profiles to GREEN (keeping Master Role `AGR_1252` at `'-1'` and Standalone/Derived unmaintained orgs at `'*'` when `p_star = 'X'`).

---

## 🎛️ Selection Screen

| Parameter | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `p_uname` | `usr02-bname` | Mandatory | SAP Target User ID |
| `p_actv` | `checkbox` | `'X'` | **Active Single Roles Only**: filters out expired role assignments (`from_dat` / `to_dat`); Composite Roles are always excluded |
| `p_star` | `checkbox` | `'X'` | **Fill Open Auths/Orgs with `"*"` (Green Profile)**: fills open non-org fields and unmaintained Standalone/Derived Org Levels with `'*'` after `S_USER_VAL` check |
| `p_test` | `checkbox` | `' '` | **Simulation Mode**: validates `[Add to Role]` authority checks, `TSTC`, and profile status without locking or saving to DB |

---

## 📊 Status Codes in ALV & Excel

| Status Code | GUI Display | Meaning | Action Taken |
| :--- | :--- | :--- | :--- |
| **`@08@ [OK]`** | Green LED | Permission already covered by user's assigned roles | Informational |
| **`@09@ [WARN]`** | Yellow LED | Empty SU53 buffer in the past 3 hours (`INFO` placeholder row) | Re-execute failing step & refresh |
| **`@0A@ [ERR]`** | Red LED | Missing authorization causing SU53 failure | Selectable for remediation |

---

## 🔧 SAP Function Modules Used

- `SUSR_USER_SU53_READ`: Reads SU53 buffer failure history.
- `PRGN_GET_COLLECTIVE_AGR_FLAG`: Excludes Composite Roles from single-role selection.
- `PRGN_ACTIVITY_GROUP_ENQUEUE` & `PRGN_ACTIVITY_GROUP_DEQUEUE`: Pre-flight lock check of the Leading Role and all derived roles right after confirmation (aborts with zero DB writes if any is locked), then explicit role locking around menu, org, and auth persistence (released before profile generation). Derived roles skipped or failed during propagation are named in the final status message.
- `PRGN_CLEAR_BUFFER`: Clears `SAPLPRGN` global buffers before saves and on rollback.
- `PRGN_STRU_LOAD_NODES` & `PRGN_STRU_SAVE_NODES`: Reads menu hierarchy nodes and persists new TCodes nested under the first folder.
- `PRGN_1250_READ_AUTH_DATA` & `PRGN_1250_SAVE_AUTH_DATA`: Reads and saves authorization instance headers (`AGR_1250`).
- `PRGN_1251_READ_FIELD_VALUES` & `PRGN_1251_SAVE_FIELD_VALUES`: Reads and saves authorization objects and fields (`AGR_1251`).
- `PRGN_1252_READ_ORG_LEVELS` & `PRGN_1252_SAVE_ORG_LEVELS`: Reads and updates Organizational Levels (`AGR_1252`).
- `PRGN_UPDATE_DATABASE` & `PRGN_SET_ACTGROUP_TIMESTAMP`: Flushes PFCG buffers and updates role timestamps.
- `SUPRN_DARK_MANIPULATE_PROFILE` & `PRGN_AUTO_GENERATE_PROFILE_NEW`: Background profile compilation with non-auth fallback.
- `PRGN_CHECK_PROFILE_STATUS`: Verifies and detects non-GREEN profile LED status for recovery.

---

## 🚀 Deployment

```bash
npm run deploy:su53
```
