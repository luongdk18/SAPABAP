# 🛡️ Z_ROLE_03B_UPDATE_OBJECT: Batch Authorization Objects Maintenance

> **Source Code**: [`src/z_role_03b_update_object.prog.abap`](../src/z_role_03b_update_object.prog.abap)  
> **Companion Script**: [`scripts/convert_role_03_org_obj.py`](../scripts/convert_role_03_org_obj.py)  
> **Sample CSV**: [`excel-templates/converted/Template_Role_03b_Auth_Objects_converted.csv`](../excel-templates/converted/Template_Role_03b_Auth_Objects_converted.csv)

Automates the mass maintenance and update of **Authorization Objects & Fields** (`AGR_1251`) across Single and Derived Roles directly from flat CSV data, enforcing strict validation against unauthorized object injection and automatically regenerating authorization profiles.

---

## 📌 Workflow

```
[ Input CSV: Role Name, Object-Field (OBJECT-FIELD), Value-Low, Value-High, Auth Instance (optional) ]
            │
            ▼  Upload via GUI_UPLOAD (UTF-8)
[ Validate Role Existence in AGR_DEFINE ]
            │
    ┌───────┴────────────────────────┐
    ▼ (Role Exists in SAP)           ▼ (Role Does Not Exist)
[ Validate Objects in AGR_1250 ]     [ Report Error: @0A@ [ERR] ]
    │
    ├─► If OBJECT does NOT exist in Role ──► SKIP (Do NOT add foreign objects!)
    │
    ├─► If FIELD does NOT exist in Object ─► SKIP
    │
    └─► If OBJECT & FIELD Exist in Role:
          ├─► Combine & consolidate instances (Col 5 surgical override; blank Col 5 preserves SU24 & soft-deletes duplicates)
          ├─► Compare current value via PRGN_1251_READ_FIELD_VALUES
          ├─► Save updated LOW / HIGH & node status via PRGN_1251_SAVE_FIELD_VALUES, PRGN_1250_SAVE_AUTH_DATA & PRGN_UPDATE_DATABASE
          ├─► Set Role Timestamp (PRGN_SET_ACTGROUP_TIMESTAMP)
          ├─► Dark Profile Generation (SUPRN_DARK_MANIPULATE_PROFILE)
          └─► Status Verification (PRGN_CHECK_PROFILE_STATUS)
                ├─► Green  ➔ @08@ [OK]
                ├─► Yellow ➔ @09@ [WARN]
                └─► Red    ➔ @0A@ [ERR]
            │
            ▼
[ Interactive ALV Cockpit with Hotspot Jump to PFCG ]
```

---

## ⚙️ Key Technical Features

1. **Strict Object Existence & Org Level Protection (Zero Injection)**:
   - Evaluates each row against the role's actual `AGR_1250` and `AGR_1251` data in SAP.
   - If an object or field from the CSV is not currently part of the role's business scope/transactions, it is **strictly skipped** and never injected into the role (wildcard-only `'*'` reset rows emitted for blank Excel cells skip silently without degrading status to `WARN`).
   - **Org Level Protection (`USORG`)**: If a field in the CSV is an Organizational Level field (e.g. `BUKRS`, `WERKS`, `EKGRP`, `KOSTL`, `PRCTR`), it is **strictly skipped** in `AGR_1251` so `$VARBL` variable bindings are never overwritten.
2. **Two-Way Synchronization vs. Append Mode (`rb_sync` / `rb_app`)**:
   - **Synchronize (`rb_sync = 'X'`, Default)**: Replaces existing values of the target `OBJECT-FIELD` with the exact list from the CSV.
   - **Append Only (`rb_app = 'X'`)**: Keeps existing values and appends only missing values from the CSV.
3. **Authorization Instance Consolidation & SU24 Protection (multiple instances of one object)**:
   - Optional **5th CSV column `auth`** (`AGR_1251-AUTH`, e.g. `T-XX12345600`) updates only that exact instance (surgical mode; unknown or inactive instance aborts the role `ERROR` with no changes).
   - Without column 5, `ACTVT` ranges/wildcards are expanded via `TACTZ` and CSV values are safely combined with existing role instances as follows:
     1. **SU24 Concrete Value Protection**: An existing field is treated as concrete SU24 when it is non-open, not single `'*'`, and all active `AGR_1251` rows have `MODIFIED = 'S'`. In **Sync** mode, when at least one non-SU24/open/`*` instance exists, pure concrete SU24 instances are preserved (`SU24 kept: ...`) and updates apply to non-SU24/open instances; pure concrete SU24 instances are only overwritten when *all* active instances of the object are pure concrete SU24 (e.g., restricting `ACTVT 01,02,03 -> 03`).
     2. **Safe Append Combination**: Multi-field CSV appends (`>= 2` fields) skip if any existing active instance already covers every CSV value, or build a new candidate instance cloning untouched/org fields from the closest existing instance; single-field CSV appends prefer non-SU24 instances and avoid widening open `'*'` display instances when adding elevated/write `ACTVT` values.
     3. **Lossless Fixed-Point Consolidation**: Repeatedly eliminates redundant subsumed/duplicate instances (Pass 1) and merges instances that share identical value sets on every field except one (Pass 2, keeping `$VARBL` org bindings and `S_TCODE` menu `'S'` vs manual `'U'` nodes separate). Pairs differing in >= 2 fields stay separate (no Cartesian escalation).
     4. **PFCG Soft-Delete (`DELETED = 'X'`)**: Redundant existing SU24/role instances absorbed during consolidation are marked `DELETED = 'X'` in `AGR_1250`/`AGR_1251` (`Consolidated: ...`) so they never generate into profiles and are not respawned by future `Z_ROLE_01` SU24 merges.
   - Simulation and real-run messages list updated/new instances, consolidated pairs, preserved SU24 instances, and already-covered skips (`Instances:`, `Consolidated:`, `SU24 kept:`, `Already covered:`).
4. **Dual-Value Support (Low & High Values)**:
   - Standard 4-column CSV format: `Role,object-field,value-low,value-high` (optional 5th column `auth`, see item 3).
   - Accommodates single values (where `value-high` is empty) and explicit intervals/ranges (`value-low` and `value-high`).
   - Backwards compatible with 3-column CSV (`Role,object-field,value`) where `LOW - HIGH` intervals are automatically split (`:` is intentionally not split to preserve paths/URLs/times).
5. **PFCG Consistency, SAP Authority Matrix & Audit Readiness**:
   - Assigns uniform field status `MODIFIED = 'G'` (**Maintained**, filling open/blank `'S'`/`'G'` fields), `'M'` (**Changed**, overriding populated `'S'`/`'M'` fields across all target rows so SAP `LSUPRNF22` preserves `AGR_1250-MODIFIED = 'M'`), or `'U'` (**Manual**, preserving `'U'` headers and field flags) and `NEU = 'O'`, updating `AGR_1250` nodes and recording timestamps via `PRGN_SET_ACTGROUP_TIMESTAMP`.
   - Enforces SAP-standard authority checks across both new added and old deleted/replaced values: `S_USER_TCD` (`TCD`) for `S_TCODE-TCD`, `S_USER_STA` (`AUTHPGMID`/`AUTHOBJTYP`/`AUTHOBJNAM`) for `S_START`, `S_USER_VAL` for all other objects, plus pre-flight `S_USER_AGR` (`64`) and `S_USER_PRO` before committing when `p_genprf = 'X'`.
6. **Dark Profile Compilation & Force `*` on All Open Auths (`p_star = 'X'`)**:
   - Automatically compiles the authorization profile in background mode (`SUPRN_DARK_MANIPULATE_PROFILE`), passing `fill_fields_with_star = p_star` and running a `fill_all_open_auth_fields` safety net if `open_auths` (`rc = 1`) occurs (filling remaining open Manual `'U'` & critical non-org fields with `'*'`, keeping the `S_RFCACL` exemption) for **100% GREEN** profiles (even Master Roles with `'-1'` orgs compile GREEN unless `AGR_1252` contains genuinely blank rows).
   - **UP-TO-DATE Profile Recovery**: When field values already match the CSV (`UP-TO-DATE`), automatically detects non-GREEN profiles with active authorization data (`no_authorization_data <> 'X'`) in both Simulation and Live runs when `p_genprf = 'X'` and compiles them to GREEN.
7. **Interactive ALV Grid**:
   - Detailed status reporting showing:
     - `File Items Cnt` (`AUTH_FILE_CNT`): Total lines in CSV for this role.
     - `Updated Fields` (`AUTH_UPD_CNT`): Number of fields successfully updated.
     - `Skipped Items` (`AUTH_SKIP_CNT`): Number of object-fields skipped (not in role / Org Level / invalid `TACTZ`).
     - `Updated Details` & `Skipped Details`: Explicit itemized summaries.
     - Single-click hotspot drill-down into transaction `PFCG`.

---

## 🎛️ Selection Screen

| Parameter | Type | Default | Description |
| :--- | :---: | :---: | :--- |
| `p_file` | File Path | - | Path to input CSV file (`..._03b_Auth_Objects_converted.csv`) |
| `p_test` | Checkbox | `'X'` | Simulation mode: parses file and validates against SAP data without modifying database |
| `p_genprf` | Checkbox | `'X'` | Automatically regenerate authorization profiles upon successful update |
| `p_star` | Checkbox | `'X'` | **Fill All Open Auths with `*`**: fills all open non-org fields (including Manual `'U'` & critical fields, excluding `S_RFCACL` `RFC_SYSID`/`RFC_CLIENT`/`RFC_USER`) with `'*'` during dark profile generation so roles finish GREEN |
| `rb_sync` | Radio | `'X'` | **Two-Way Synchronize (Replace Field Values with CSV)** |
| `rb_app` | Radio | `' '` | **Append Only (Add New Values, Keep Existing Values)** |

---

## 📊 CSV File Format

Standard 4-column format:
```csv
Role,object-field,value-low,value-high
Z_FI_PERIOD_CONTROL_1000,F_FAGL_SEG-SEGMENT,*,
Z_FI_PERIOD_CONTROL_1000,F_BUK_BUPL-BUPLA,*,
Z_FI_PERIOD_CONTROL_1000,K_ORDER-AUFART,*,
Z_FI_PERIOD_CONTROL_1000,A_S_ANLKL-ANLKL,*,
Z_FI_PERIOD_CONTROL_1000,F_UKM_SGMT-UKM_SGMNT,*,
Z_FI_PERIOD_CONTROL_1000,K_KEKO-KLVAR,*,
Z_FI_JOURNAL_POST_1000,C_PROJ_VNR-PS_VERNR,00000000,00000080
```

---

## 🔧 SAP Function Modules Used

- `PRGN_ACTIVITY_GROUP_ENQUEUE` & `PRGN_ACTIVITY_GROUP_DEQUEUE`: Explicit role locking around field reads and writes.
- `PRGN_CLEAR_BUFFER`: Clears internal `SAPLPRGN` global buffers before saves and on rollback.
- `PRGN_1250_READ_AUTH_DATA` & `PRGN_1250_SAVE_AUTH_DATA`: Reads and aligns authorization instance status flags (`AGR_1250`).
- `PRGN_1251_READ_FIELD_VALUES` & `PRGN_1251_SAVE_FIELD_VALUES`: Reads and updates active authorization fields (`AGR_1251`).
- `PRGN_UPDATE_DATABASE`: Flushes PFCG buffers to database with audit change documents.
- `PRGN_SET_ACTGROUP_TIMESTAMP`: Updates role modification timestamp.
- `SUPRN_DARK_MANIPULATE_PROFILE`: Recompiles authorization profile in dark mode.
- `PRGN_CHECK_PROFILE_STATUS`: Verifies resulting profile LED indicator.

---

## 🚀 Deployment

```bash
npm run deploy:role:03b
# or deploy 03a, 03b, and 03c together:
npm run deploy:role:03
```
