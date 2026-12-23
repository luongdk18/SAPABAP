# 🛡️ Z_ROLE_03C_UPDATE_ACTIVITY: Batch Authorization Activity Maintenance

> **Source Code**: [`src/z_role_03c_update_activity.prog.abap`](../src/z_role_03c_update_activity.prog.abap)  
> **Target Objects**: Authorization Activity Fields (`ACTVT`, `PS_ACTVT`, etc.)  
> **Deployment Command**: `npm run deploy:role:03c`

Automates the mass maintenance and update of **Activity fields** (`ACTVT`, `PS_ACTVT`) across Single and Derived Roles directly from flat CSV data, preserving all other authorization fields and automatically regenerating authorization profiles.

---

## 📌 Workflow

```
[ Input CSV: Role Name, Field, Value-Low, Value-High ]
            │
            ▼  Upload via GUI_UPLOAD (UTF-8)
[ Validate Role Existence in AGR_DEFINE ]
            │
    ┌───────┴────────────────────────┐
    ▼ (Role Exists in SAP)           ▼ (Role Does Not Exist)
[ Read Auth Objects & Fields via     [ Report Error: @0A@ [ERR] ]
  PRGN_1251_READ_FIELD_VALUES ]
    │
    ├─► If OBJECT does NOT contain target field (e.g., ACTVT) ──► KEPT UNTOUCHED
    │
    ├─► All other authorization fields (BUKRS, WERKS, etc.)   ──► STRICTLY PRESERVED
    │
    └─► If OBJECT contains target field:
          ├─► Compare current activity value(s)
          ├─► Update matching field values via PRGN_1251_SAVE_FIELD_VALUES & PRGN_1250_SAVE_AUTH_DATA
          ├─► Flush changes with PRGN_UPDATE_DATABASE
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

1. **Selective Field Targeting & Strict Field/Org Validation**:
   - Rejects composite `OBJECT-FIELD` syntax as well as transaction/start authorization fields (`TCD`, `AUTHPGMID`, `AUTHOBJTYP`, `AUTHOBJNAM`), directing users to `Z_ROLE_03B_UPDATE_OBJECT`.
   - Enforces **Organizational Level Protection (`USORG`)**, blocking updates to Org Level fields (e.g., `BUKRS`, `WERKS`, `KOSTL`) so `$VARBL` bindings in `AGR_1251`/`AGR_1252` remain intact.
   - **Basis/Security Object Protection**: Automatically skips sensitive system objects (`S_RFC`, `S_GUI`, `S_TABU_DIS`, `S_TABU_NAM`, `S_DEVELOP`, `S_USER_*`, `S_DATASET`) during bulk `ACTVT` updates and reports protected objects in ALV.
   - Automatically zero-pads single-digit numeric `ACTVT` values (`1`–`9` → `01`–`09`), validates `ACTVT` values against table `TACTZ` (writing literal `'*'` when exact `'*'` is given, while expanding/validating partial wildcards via portable ABAP `CP` and `low-high` ranges against `TACTZ`), and enforces SAP-standard `S_USER_VAL` checks across both old replaced and new added values (requiring `'*'` whenever `high <> low` or wildcards `*`/`+` appear), plus pre-flight `S_USER_AGR` (`64`) and `S_USER_PRO` when `p_genprf = 'X'`.
   - Scans all authorization objects and authorizations (`AUTH`) in each role; if an object does not contain the target field, it remains untouched.
2. **Preservation of Organizational and Business Data**:
   - Non-target authorization fields (e.g., `BUKRS`, `WERKS`, `KOSTL`, `AUFART`) under the same object are strictly preserved.
3. **100% SAP Standard API Compliance**:
   - Zero direct database modifications.
   - Saves updates via `PRGN_1251_SAVE_FIELD_VALUES`, `PRGN_1250_SAVE_AUTH_DATA`, and commits via `PRGN_UPDATE_DATABASE`.
4. **Dark Profile Compilation & Force `*` on All Open Auths (`p_star = 'X'`)**:
   - Automatically compiles authorization profiles in background mode (`SUPRN_DARK_MANIPULATE_PROFILE`), passing `fill_fields_with_star = p_star` and running a `fill_all_open_auth_fields` safety net if `open_auths` (`rc = 1`) occurs (filling remaining open Manual `'U'` & critical non-org fields with `'*'`, keeping the `S_RFCACL` exemption) for **100% GREEN** profiles (including Master Roles with `'-1'` orgs unless `AGR_1252` contains genuinely blank rows).
   - **UP-TO-DATE Profile Recovery**: When activity values already match the CSV (`UP-TO-DATE`), automatically detects non-GREEN profiles with active authorization data (`no_authorization_data <> 'X'`) in both Simulation and Live runs when `p_genprf = 'X'` and compiles them to GREEN.
5. **Interactive ALV Grid**:
   - Displays detailed status reporting:
     - `Total Role Objects` (`OBJ_SCAN_CNT`): Total objects checked in role.
     - `Objects with Field` (`OBJ_FLD_CNT`): Number of objects containing the target activity field.
     - `Updated Auths` (`OBJ_UPD_CNT`): Number of authorization instances (`AUTH`) whose activity values were changed.
     - `New Activity Values` (`NEW_VAL_STR`): Summary string of applied activities (e.g., `03`, `08`, `F4`, `*`).
     - `Updated Objects` (`OBJ_UPD_DET`): Itemized list of modified objects (e.g., `F_BKPF_BUK`, `F_BKPF_KOA`).
     - Single-click hotspot drill-down to transaction `PFCG`.

---

## 🎛️ Selection Screen

| Parameter | Type | Default | Description |
| :--- | :---: | :---: | :--- |
| `p_file` | File Path | - | Path to input CSV file (`..._03c_Activity_converted.csv`) |
| `p_test` | Checkbox | `'X'` | Simulation mode: parses file and validates against SAP data without modifying database |
| `p_genprf` | Checkbox | `'X'` | Automatically regenerate authorization profiles upon successful update |
| `p_star` | Checkbox | `'X'` | **Fill All Open Auths with `*`**: fills all open non-org fields (including Manual `'U'` & critical fields, excluding `S_RFCACL` `RFC_SYSID`/`RFC_CLIENT`/`RFC_USER`) with `'*'` during dark profile generation so roles finish GREEN |
| `rb_sync` | Radio | `'X'` | **Two-Way Synchronize (Replace Activity Values with CSV)** |
| `rb_app` | Radio | `' '` | **Append Only (Add New Activities, Keep Existing Activities)** |

---

## 📊 CSV File Format

Standard 4-column format:
```csv
Role Name,Field,Value-Low,Value-High
Z_FI_GL_MASTER_MAINT_1000,ACTVT,03,
Z_FI_GL_MASTER_MAINT_1000,ACTVT,08,
Z_FI_GL_MASTER_MAINT_1000,ACTVT,F4,
Z_PS_PROJECT_MAINT_1000,PS_ACTVT,*,
```

Column definitions:
1. **Col 1 (Role Name)**: Target Single or Derived Role in SAP.
2. **Col 2 (Field)**: Target Activity field name (`ACTVT`, `PS_ACTVT`).
3. **Col 3 (Value-Low)**: Activity value (e.g., `01` Create, `02` Change, `03` Display, `08` Display Change Docs, `*` All).
4. **Col 4 (Value-High)**: Optional high value for ranges.

---

## 🔧 SAP Function Modules Used

- `PRGN_ACTIVITY_GROUP_ENQUEUE` & `PRGN_ACTIVITY_GROUP_DEQUEUE`: Explicit role locking around field reads and writes.
- `PRGN_CLEAR_BUFFER`: Clears internal `SAPLPRGN` global buffers before saves and on rollback.
- `PRGN_1250_READ_AUTH_DATA` & `PRGN_1250_SAVE_AUTH_DATA`: Reads and aligns authorization instance status flags (`AGR_1250`).
- `PRGN_1251_READ_FIELD_VALUES` & `PRGN_1251_SAVE_FIELD_VALUES`: Reads and saves active authorization fields (`AGR_1251`).
- `PRGN_UPDATE_DATABASE`: Flushes PFCG buffers to database with audit change documents.
- `PRGN_SET_ACTGROUP_TIMESTAMP`: Updates role modification timestamp.
- `SUPRN_DARK_MANIPULATE_PROFILE`: Recompiles authorization profile in dark mode.
- `PRGN_CHECK_PROFILE_STATUS`: Verifies resulting profile LED indicator.
