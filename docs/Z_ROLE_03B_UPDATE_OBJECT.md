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
          ├─► Resolve target instance (AUTH): CSV col 5 / covered / best exact match / ERROR if ambiguous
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
   - If an object or field from the CSV is not currently part of the role's business scope/transactions, it is **strictly skipped** and never injected into the role.
   - **Org Level Protection (`USORG`)**: If a field in the CSV is an Organizational Level field (e.g. `BUKRS`, `WERKS`, `EKGRP`, `KOSTL`, `PRCTR`), it is **strictly skipped** in `AGR_1251` so `$VARBL` variable bindings are never overwritten.
2. **Two-Way Synchronization vs. Append Mode (`rb_sync` / `rb_app`)**:
   - **Synchronize (`rb_sync = 'X'`, Default)**: Replaces existing values of the target `OBJECT-FIELD` with the exact list from the CSV.
   - **Append Only (`rb_app = 'X'`)**: Keeps existing values and appends only missing values from the CSV.
3. **Authorization Instance Resolution (multiple instances of one object)**:
   - Optional **5th CSV column `auth`** (`AGR_1251-AUTH`, e.g. `T-XX12345600`) targets exactly that instance. An unknown or inactive instance makes the role `ERROR` with no changes.
   - Without column 5, all non-org rows of the same object in a role (with `ACTVT` ranges/wildcards expanded via `TACTZ`) form one group, and all groups are pre-resolved on the unmodified role snapshot before any in-memory update, as follows:
     1. **Zero or one active instance**: applied as before.
     2. **Already covered**: if one instance already grants every group value (Append: exact value, `'*'`, range or safe pattern coverage; Sync: identical value set), nothing changes and the result shows `Already covered: <OBJECT> by <AUTH>`.
     3. **Best exact match**: otherwise the instance with the most exact value matches across the group's fields is updated. Example: instances A (`ACTVT=03`, `DICBERCLS=*`) and B (`ACTVT=03`, `DICBERCLS=FC31`); CSV rows `S_TABU_DIS-ACTVT,02` and `S_TABU_DIS-DICBERCLS,FC31` select B only.
     4. **Ambiguous**: a tie or no exact match on several instances makes the role `ERROR` with no changes; add column 5.
     5. **Widening guard**: if the auto-selected instance would get a new write activity (`01`, `02`, `06`, `*` or a range) while another field outside the CSV group is `'*'`, the role is `ERROR` until the instance is confirmed in column 5.
   - Simulation and real-run messages list every changed instance, e.g. `Instances: S_TABU_DIS/T-XX12345600 ACTVT: 03 -> 02,03`.
4. **Dual-Value Support (Low & High Values)**:
   - Standard 4-column CSV format: `Role,object-field,value-low,value-high` (optional 5th column `auth`, see item 3).
   - Accommodates single values (where `value-high` is empty) and explicit intervals/ranges (`value-low` and `value-high`).
   - Backwards compatible with 3-column CSV (`Role,object-field,value`) where `LOW - HIGH` intervals are automatically split (`:` is intentionally not split to preserve paths/URLs/times).
5. **PFCG Consistency, SAP Authority Matrix & Audit Readiness**:
   - Assigns uniform field status `MODIFIED = 'G'` (**Maintained**, filling open/blank `'S'`/`'G'` fields), `'M'` (**Changed**, overriding populated `'S'`/`'M'` fields across all target rows so SAP `LSUPRNF22` preserves `AGR_1250-MODIFIED = 'M'`), or `'U'` (**Manual**, preserving `'U'` headers and field flags) and `NEU = 'O'`, updating `AGR_1250` nodes and recording timestamps via `PRGN_SET_ACTGROUP_TIMESTAMP`.
   - Enforces SAP-standard authority checks across both new added and old deleted/replaced values: `S_USER_TCD` (`TCD`) for `S_TCODE-TCD`, `S_USER_STA` (`AUTHPGMID`/`AUTHOBJTYP`/`AUTHOBJNAM`) for `S_START`, `S_USER_VAL` for all other objects, plus pre-flight `S_USER_AGR` (`64`) and `S_USER_PRO` before committing when `p_genprf = 'X'`.
6. **Dark Profile Compilation & Open Field Fill (`p_star = 'X'`)**:
   - Automatically compiles the authorization profile in background mode (`SUPRN_DARK_MANIPULATE_PROFILE`), passing `fill_fields_with_star = p_star` so untouched open fields fill with `'*'` for **100% GREEN** profiles (even Master Roles with `'-1'` orgs compile GREEN unless `AGR_1252` contains genuinely blank rows).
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
| `p_star` | Checkbox | `'X'` | **Fill Open Fields with `*`**: fills open non-org fields (`AGR_1251`) with `'*'` during dark profile generation so roles finish GREEN |
| `rb_sync` | Radio | `'X'` | **Two-Way Synchronize (Replace Field Values with CSV)** |
| `rb_app` | Radio | `' '` | **Append Only (Add New Values, Keep Existing Values)** |

---

## 📊 CSV File Format

Standard 4-column format:
```csv
Role,object-field,value-low,value-high
Z_FI_PERIOD_CONTROL_1000,F_FAGL_SEG-SEGMENT,*,
Z_FI_PERIOD_CONTROL_1000,F_BUK_BUPL-BUPLA,*,
Z_FI_PERIOD_CONTROL_1000,K_CSKS-KOSTL,1000*,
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
