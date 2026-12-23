# 🏢 Z_ROLE_03A_UPDATE_ORG: Batch Organizational Levels Maintenance

> **Source Code**: [`src/z_role_03a_update_org.prog.abap`](../src/z_role_03a_update_org.prog.abap)  
> **Companion Script**: [`scripts/convert_role_03_org_obj.py`](../scripts/convert_role_03_org_obj.py)  
> **Org Levels Reference**: [`excel-templates/Org_Levels.csv`](../excel-templates/Org_Levels.csv)  
> **Sample CSV**: [`excel-templates/converted/Template_Role_03a_Org_Levels_converted.csv`](../excel-templates/converted/Template_Role_03a_Org_Levels_converted.csv)

Automates the mass maintenance and update of **Organizational Levels** (`AGR_1252`) across Single and Derived Roles directly from flat CSV data (supporting both **Two-Way Sync** and **Append Only** modes), and integrates the **Repair `$VARBL` Bindings** workflow (formerly `Z_ROLE_03A_UPDATE_ORG_FIX`) to heal broken `AGR_1251`/`AGR_1250` bindings, auto-heal parent Master Roles, and regenerate authorization profiles in dark mode.

---

## 📌 Workflow

```
[ Operation Mode Selection ]
    ├─► Mode 1: Update Org Levels from CSV (rb_m_csv = 'X')
    │     ├─► Two-Way Sync (rb_sync): Replace listed Org Levels with CSV values;
    │     │     unlisted Org Levels -> '*' (Standalone/Derived if p_astnon='X', else parent/space or '-1' on Master)
    │     ├─► Append Only (rb_app): Merge CSV values into existing Org Levels
    │     │     (never deletes existing values); fill empty/'-1' -> '*' if p_astnon = 'X' (Derived/Standalone)
    │     ├─► Auto-Heal Parent Master Role & Rebind AGR_1251 -> $VARBL (p_fix51 = 'X')
    │     └─► Dark Profile Generation (SUPRN_DARK_MANIPULATE_PROFILE) & Status Check
    │
    └─► Mode 2: Repair $VARBL Bindings Only (rb_m_fix = 'X', merged from 03A_FIX)
          ├─► Select target roles via Role Select-Option (s_role) and/or CSV file (p_file)
          ├─► Auto-Heal Parent Master Role AGR_1251 -> $VARBL (p_parhea = 'X')
          ├─► Rebind Target Role AGR_1251 -> $VARBL (MODIFIED='S', NEU='O'), including overridden 'G'/'M'/'U' org values; preserve manually added 'U' object headers
          ├─► Preserve existing AGR_1252 values; set empty/'-1' -> '*' on Derived/Standalone Roles (if p_astnon = 'X', excl. $RFC_*)
          └─► Dark Profile Generation & Traffic-Light Verification
            │
            ▼
[ Interactive ALV Cockpit with Hotspot Jump to PFCG ]
```

---

## ⚙️ Key Technical Features

1. **Dual Operation Modes (`rb_m_csv` / `rb_m_fix`)**:
   - **CSV Org Level Maintenance (`rb_m_csv`)**: Mass-update `AGR_1252` from normalized CSV with **Two-Way Sync (`rb_sync`)** or **Append Only (`rb_app`)**.
   - **Repair `$VARBL` Bindings Only (`rb_m_fix`)**: Diagnose and repair roles with Red traffic lights or broken `"Manually"` (`MODIFIED = 'U'`) Org Level bindings directly by `s_role` range or CSV file without altering valid Org Level values.
2. **Automatic Variable Normalization**: Supports `$BUKRS`, `$WERKS`, or auto-prefixes missing `$` signs, and applies SAP ALPHA zero-padding for numeric 10-char Cost Centers (`$KOSTL`) and Profit Centers (`$PRCTR`).
3. **Variable Binding Restoration (`p_fix51 = 'X'`) & Parent Master Auto-Heal (`p_parhea = 'X'`)**: Restores ALL active overridden/corrupted Org Level fields in `AGR_1251` — including concrete `'G'`/`'M'`/`'U'` overrides — back to `$VARBL` (`MODIFIED = 'S'`, `NEU = 'O'`) with symmetric `S_USER_VAL` (`$ORGVALUE$`) checks across both replaced concrete overrides and rebound `AGR_1252` values; re-evaluates `'M'`/`'G'` `AGR_1250` headers of healed authorizations per `LSUPRNF22` while preserving manually added `'U'` object headers (unchecking `p_fix51` in Mode 1 preserves existing `AGR_1251` overrides).
   - **Heal-safe value carry-over**: on **Derived and Standalone roles**, when the heal replaces a concrete `AGR_1251` org value (e.g. `BUKRS = '1000'`) with `$VARBL`, and that variable is not in the CSV and has no maintained value in `AGR_1252`, the former concrete value(s) are written into `AGR_1252` instead of the `p_astnon` default (`'*'`) or space (Master Roles always remain `'-1'`). This applies to Sync, Append and Repair modes, so healing never widens a role's effective access. If several objects held different values for the same variable, all of them are carried over. The result message lists the affected variables.
4. **Guaranteed Green Auths & Org Levels (`p_star = 'X'`, `p_astnon = 'X'`)**: Defaults unmaintained Org Levels (`AGR_1252`) to `'*'` on **Derived and Standalone Single Roles** (`p_astnon = 'X'`, excluding critical `$RFC_*` variables and keeping Master Roles at `'-1'`; when `p_astnon = ' '` on Derived Roles, falls back to concrete parent Master values excluding `'$'`/`'-1'`, else blank spaces). Supports the `$ALL`=`*` sentinel row emitted by `convert_role_03_org_obj.py` when all Org columns of a Derived role are cleared in Excel, resetting all non-`$RFC_*` org levels of that role to `'*'` cleanly. When `p_star = 'X'`, passes `fill_fields_with_star = 'X'` to `SUPRN_DARK_MANIPULATE_PROFILE` and runs a `fill_all_open_auth_fields` safety net if `open_auths` (`rc = 1`) occurs (filling remaining open Manual `'U'` & critical non-org fields with `'*'`, keeping the `S_RFCACL` exemption) so roles achieve **100% GREEN** (including `UP-TO-DATE` profile recovery when `led_color <> 'GREEN'` and `no_authorization_data <> 'X'`).
5. **Standard SAP `$ORGVALUE$` Authority & Locking Lifecycle**: Enforces per-role `S_USER_AGR` (`02`/`03`, plus `64` and `S_USER_PRO` when generating profiles), SAP-standard `S_USER_VAL` (`OBJECT = '$ORGVALUE$'`, `AUTH_FIELD = <varbl+1>`, requiring `'*'` for ranges and checking both old replaced and new added values), `PRGN_ACTIVITY_GROUP_ENQUEUE` / `DEQUEUE` lifecycle, `PRGN_1252_SAVE_ORG_LEVELS`, `SUPRN_DARK_MANIPULATE_PROFILE` (only skipping Master Roles that have genuinely blank `AGR_1252` rows), and `PRGN_CHECK_PROFILE_STATUS`.

---

## 🎛️ Selection Screen

| Parameter | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `rb_m_csv` | Radio (`rrun`) | `'X'` | Mode 1: Update Org Levels from CSV file |
| `rb_m_fix` | Radio (`rrun`) | `' '` | Mode 2: Repair `$VARBL` bindings only (merged from `03A_FIX`) |
| `p_file` | `localfile` | Optional* | Path to normalized CSV file (mandatory in CSV mode; optional in Repair mode) |
| `s_role` | Select-Option | Optional* | Target Role range (used in Repair `$VARBL` mode) |
| `rb_sync` | Radio (`rmod`) | `'X'` | **Two-Way Sync**: Replace listed Org Levels; unlisted -> `'*'` (Derived/Standalone if `p_astnon` & non-critical), else parent concrete values / space (or `'-1'` on Master) |
| `rb_app` | Radio (`rmod`) | `' '` | **Append Only**: Merge CSV values into existing Org Levels without deleting existing values |
| `p_test` | Checkbox | `'X'` | Simulation mode (validates all rules without updating database) |
| `p_genprf` | Checkbox | `'X'` | Automatically regenerate authorization profiles |
| `p_star` | Checkbox | `'X'` | **Fill All Open Auths with `*`**: fills all open non-org fields (including Manual `'U'` & critical fields, excluding `S_RFCACL` `RFC_SYSID`/`RFC_CLIENT`/`RFC_USER`) with `'*'` during dark profile generation so roles finish GREEN |
| `p_astnon` | Checkbox | `'X'` | Default unmaintained/empty Org Levels to `'*'` on Derived & Standalone Roles |
| `p_fix51` | Checkbox | `'X'` | Heal/restore overridden or corrupted Org Variable bindings in `AGR_1251` to `$VARBL` (locked ON in Mode 2; uncheck in Mode 1 to keep existing overrides) |
| `p_parhea` | Checkbox | `'X'` | Auto-heal parent Master Role `$VARBL` bindings before fixing Derived Roles |

---

## 📊 Status Codes in ALV & Excel

| Status Code | GUI Display | Meaning | Action Taken |
| :--- | :--- | :--- | :--- |
| **`@08@ [OK]`** | Green LED | Org Levels updated/repaired and profile compiled successfully (Green status) | `UPDATED` / `FIXED` / `UP-TO-DATE` / `SIMULATE` |
| **`@09@ [WARN]`** | Yellow LED | Composite role skipped, empty auth data, Yellow profile, or parent/CSV warning | `UPDATED` / `FIXED` / `UP-TO-DATE` / `COMPOSITE` / `NO-AUTH` / `WARNING` / `SIMULATE` |
| **`@0A@ [ERR]`** | Red LED | Role does not exist, authority/lock failure, or Red profile error | `ERROR` / `WARNING` |

---

## 📊 CSV File Format

```csv
Role,Org_Level,value-low,value-high
Z_FI_PERIOD_CONTROL_1000,$ERKRS,1000,
Z_FI_PERIOD_CONTROL_1000,$KOKRS,1000,
Z_FI_PERIOD_CONTROL_1000,$BUKRS,1000,
Z_FI_PERIOD_CONTROL_1000,$WERKS,1000,
Z_FI_PERIOD_CONTROL_1000,$PRCTR,1000*,
Z_FI_JOURNAL_POST_2000,$KOKRS,1000,
Z_FI_JOURNAL_POST_2000,$BUKRS,2000,
Z_FI_JOURNAL_POST_2000,$WERKS,*,
```

---

## 🔧 SAP Function Modules Used

- `PRGN_ACTIVITY_GROUP_ENQUEUE` & `PRGN_ACTIVITY_GROUP_DEQUEUE`: Explicit role locking across Org Level & binding reads/writes.
- `PRGN_CLEAR_BUFFER`: Clears internal `SAPLPRGN` global buffers before saves and on rollback.
- `PRGN_1252_READ_ORG_LEVELS`: Reads active organizational levels into buffer.
- `PRGN_1252_SAVE_ORG_LEVELS`: Saves maintained Org Levels via standard PFCG engine.
- `PRGN_1251_READ_FIELD_VALUES` & `PRGN_1251_SAVE_FIELD_VALUES`: Restores Org variable references in authorization fields to Standard status (`p_fix51`).
- `PRGN_1250_READ_AUTH_DATA` & `PRGN_1250_SAVE_AUTH_DATA`: Reads and re-evaluates `'M'`/`'G'` authorization headers of healed authorizations in `AGR_1250` per `LSUPRNF22` while preserving manually added `'U'` object headers.
- `PRGN_UPDATE_DATABASE`: Flushes PFCG buffers to database with audit change documents.
- `PRGN_SET_ACTGROUP_TIMESTAMP`: Updates role modification timestamp.
- `SUPRN_DARK_MANIPULATE_PROFILE`: Recompiles authorization profile in dark mode.
- `PRGN_CHECK_PROFILE_STATUS`: Verifies resulting profile LED indicator (`no_authorization_data`, `led_color`).

---

## 🚀 Deployment

```bash
npm run deploy:role:03a
# or deploy 03a, 03b, and 03c together:
npm run deploy:role:03
```
