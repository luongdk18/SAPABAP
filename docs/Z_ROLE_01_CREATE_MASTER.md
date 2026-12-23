# 🏗️ Z_ROLE_01_CREATE_MASTER: Batch Master Role Creation

> **Source Code**: [`src/z_role_01_create_master.prog.abap`](../src/z_role_01_create_master.prog.abap)  
> **Companion Script**: [`scripts/convert_role_01_master.py`](../scripts/convert_role_01_master.py)  
> **Sample CSV**: [`excel-templates/converted/Template_Role_01_Master_converted.csv`](../excel-templates/converted/Template_Role_01_Master_converted.csv)

Automates the mass creation and updating of **Master Single Roles** directly from CSV, builds structured menu folder hierarchies, validates TCodes in `TSTC`, defaults Organizational Levels to `'-1'`, suppresses generic PFCG comments, and compiles runtime authorization profiles in dark mode.

---

## 📌 Workflow

```
[ Input CSV: Role Name, Role Desc, TCode ]
            │
            ▼  Upload via GUI_UPLOAD (UTF-8)
[ Group TCodes & Validate against TSTC ]
            │
    ┌───────┴────────────────────────┐
    ▼ (Valid TCodes Exist)           ▼ (No Valid TCodes / N/A)
[ PRGN_RFC_CREATE_ACTIVITY_GROUP ]   [ PRGN_RFC_CREATE_AGR_MULTIPLE ]
  - Create Role & Menu Folder          - Create Empty Role Shell
  - Nest Valid TCodes                  - Clean AGR_TEXTS
  - Default AGR_1252 to '-1'           - (No menu/auth data: shell only)
  - Dark Profile Generation            - Status: @09@ [WARN]
  - Status: @08@ [OK] / @09@ [WARN]
            │
            ▼
[ Interactive ALV Cockpit with One-Click PFCG Hotspot ]
```

---

## ⚙️ Key Technical Features

1. **Exact Description Spacing**: Reads role descriptions without destructive `CONDENSE`, preserving whitespace in role titles and menu folder names.
2. **Comment Suppression**: Automatically removes the default SAP comment line (`"The role was created automatically..."`) from `AGR_TEXTS`.
3. **Template Org Level Architecture (`p_orgdef`) & Force `*` on All Open Auths (`p_star = 'X'`)**:
   - Controlled by `p_orgdef` (`DEFAULT 'X'`): when checked, normalizes all Master Role `AGR_1252` Org Levels to `'-1'` (`'-1'` is non-initial and non-`$VARBL`, so SAP compiles Master Roles to **100% GREEN**); when unchecked, sets non-RFC Master Org Levels to `'*'` (with `S_USER_VAL` check and `$RFC_*` exemption).
   - Preserves all concrete SU24 proposal values (`MODIFIED = 'S'`) and Master manual objects (`MODIFIED = 'U'`) via `SUPRN_AUTH_DATA_IN_EXP_MODE( expert_mode = 'M' )`.
   - When `p_star = 'X'`, passes `fill_fields_with_star = 'X'` to `SUPRN_DARK_MANIPULATE_PROFILE` and runs a `fill_all_open_auth_fields` safety net if `open_auths` (`rc = 1`) occurs (filling remaining open non-org fields — **including Manual `'U'` and critical fields** skipped by SAP `LSUPRNF31` `check_critical_flds`, plus missing `TOBJ` fields — with `'*'` while keeping the `S_RFCACL` `RFC_SYSID`/`RFC_CLIENT`/`RFC_USER` exemption) so roles finish **100% GREEN**.
   - Post-compilation, all Org Level fields in `AGR_1251` are verified/restored to their dynamic variable pointers (`$VARBL`) with Standard status (`MODIFIED = 'S'`, `NEU = 'O'`) while preserving decoupled concrete `'G'/'M'/'U'` overrides.
   - **UP-TO-DATE Profile & Derived Drift Recovery**: Even when role menus already match (`UP-TO-DATE`), if `p_genprf = 'X'` and `PRGN_CHECK_PROFILE_STATUS` is not `'GREEN'` (and role has authorization data), compiles the Master Role profile (and adjusts child roles if enabled). When Master is already `GREEN` and `p_adjder = 'X'`, `check_derived_auth_drift` checks whether any child Derived role is out-of-sync with Master's active `AGR_1250`/`AGR_1251` (e.g. Master manual object added) and triggers `adjust_derived_roles`.
4. **Automatic Child Derived Role Synchronization (`p_adjder = 'X'`) & Option A Manual Object Preservation**:
   - Automatically detects all inheriting Derived Single Roles linked in `AGR_DEFINE` (`parent_agr = master_role`).
   - Propagates updated authorization objects (including Master manual `'U'` objects) down to child roles using `PRGN_RFC_CREATE_DERIVATION`.
   - **Master-First Manual Object Sync (Option A / Choice 1)**: Snapshots active `MODIFIED = 'U'` manual instances on each Derived role before derivation; after `PRGN_RFC_CREATE_DERIVATION`, restores **only** Derived-only manual instances whose `OBJECT` does **not** exist on Master. Whenever an `OBJECT` exists on Master, Master's definition wins 100%.
   - **Strictly preserves and restores** all existing child Organizational Levels (`AGR_1252`) and safeguards `AGR_1251` org variable bindings (`MODIFIED = 'S'`), preventing customized Company Codes, Plants, or Orgs from being overwritten.
   - When `p_star = 'X'`, verifies SAP standard `AUTHORITY-CHECK OBJECT 'S_USER_VAL'` (`OBJECT = '$ORGVALUE$'`, `AUTH_FIELD = <varbl+1>`, `AUTH_VALUE = '*'`), excludes critical `$RFC_*` variables, defaults remaining unmaintained child org levels and all open non-org fields (including manual/critical via `fill_all_open_auth_fields`) to `'*'`, and compiles child profiles to GREEN.
5. **Non-Blocking TCode Validation**: If a TCode exceeds 20 chars or does not exist in `TSTC`, it is excluded from the menu and reported in a dedicated `Invalid TCodes` column with `@09@ [WARN]` instead of aborting role creation.
6. **Two-Way Menu Synchronization & Single-Folder Normalization (`p_upd = 'X'`)**:
   - Compares existing role menu TCodes in `AGR_TCODES` against incoming CSV entries.
   - **Adds Missing TCodes** (`lt_tcodes_to_add`): appends new TCode nodes to the folder hierarchy.
   - **Removes Surplus TCodes** (`lt_tcodes_to_del`): prunes obsolete nodes from `AGR_SHIER` / `AGR_SHIERT`.
   - **Single-Folder Normalization (`normalize_single_folder_menu`)**: Enforces **exactly 1 root folder** (`parent_id = 1`, `object_id >= 2`, `menu_level = 1`) named after `Role Description` from CSV (updates existing folder text in `sy-langu`/`'E'`), moves **all** non-folder nodes (including pre-existing loose/root TCodes) under that single folder (`menu_level = 2`), and removes any extra folders — even when TCodes are unchanged. Reported in both Simulation and Live runs.
   - Commits the menu change (`COMMIT WORK AND WAIT`) while the role is still locked, then releases the lock before profile generation. A later profile-generation failure therefore cannot roll back the menu; the row ends in `WARN` with the profile/org warning.
   - Merges authorizations (`SUPRN_AUTH_DATA_IN_EXP_MODE` mode `'M'`) to sync added/removed transaction proposals while preserving Master manual objects and custom field restrictions.
   - Reports added and deleted transaction lists in dedicated ALV columns (`TCODES_ADD`, `TCODES_DEL`).

---

## 🎛️ Selection Screen

| Parameter | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `p_file` | `localfile` | Mandatory | Path to normalized CSV file |
| `p_test` | `checkbox` | `'X'` | Simulation mode (validates without writing to database) |
| `p_upd` | `checkbox` | `'X'` | Update existing roles (synchronize description & missing TCodes) |
| `p_sync` | `checkbox` | `'X'` | Two-Way Sync Menu: when checked (`'X'`), removes surplus TCodes not in CSV; when unchecked (`' '`), appends missing TCodes only |
| `p_genprf`| `checkbox` | `'X'` | Automatically generate authorization profiles in dark mode |
| `p_orgdef`| `checkbox` | `'X'` | **Master Org = -1 (Off = `*`)**: sets Master `AGR_1252` Org Levels to `'-1'` when checked, or `'*'` (excluding `$RFC_*`) when unchecked |
| `p_star` | `checkbox` | `'X'` | **Fill All Open Auths with `*`**: fills all open non-org fields (including Manual `'U'` and critical fields, excluding `S_RFCACL` `RFC_SYSID`/`RFC_CLIENT`/`RFC_USER`) and unmaintained child derived orgs (`AGR_1252`, excluding `$RFC_*`) with `'*'` for GREEN profiles |
| `p_chktc` | `checkbox` | `'X'` | Verify transaction codes against table `TSTC` |
| `p_adjder`| `checkbox` | `'X'` | Automatically push updated auth objects to child derived roles (preserves Org Levels) |

---

## 📊 Status Codes in ALV & Excel

| Status Code | GUI Display | Meaning | Action Taken |
| :--- | :--- | :--- | :--- |
| **`@08@ [OK]`** | Green LED | Role created/updated cleanly, simulation passed, or already up-to-date | `CREATED` / `UPDATED` / `SIMULATED` / `UP-TO-DATE` |
| **`@09@ [WARN]`** | Yellow LED | Role has no TCodes (`N/A`), invalid TCodes excluded, profile/child/text warning, or skipped | `CREATED` / `UPDATED` / `SIMULATED` / `UP-TO-DATE` / `SKIPPED` |
| **`@0A@ [ERR]`** | Red LED | Role creation/update failed (authority, lock, description, or BAPI error) | `ERROR` |

---

## 🔧 SAP Function Modules Used

- `PRGN_ACTIVITY_GROUP_ENQUEUE` & `PRGN_ACTIVITY_GROUP_DEQUEUE`: Explicit role locking around menu, org, and binding updates (released before dark profile generation).
- `PRGN_CLEAR_BUFFER`: Clears `SAPLPRGN` global buffers before saves and on rollback.
- `PRGN_RFC_CREATE_ACTIVITY_GROUP`: Creates role structure and menu folder with transactions.
- `PRGN_RFC_CREATE_AGR_MULTIPLE`: Creates empty role shell definition.
- `PRGN_RFC_CHANGE_TEXTS`: Standard FM to maintain role description and strip automatic comment lines.
- `PRGN_STRU_LOAD_NODES` & `PRGN_STRU_SAVE_NODES`: Reads and updates role menu folders and TCode hierarchy nodes (`AGR_SHIER`/`AGR_SHIERT`).
- `PRGN_RFC_CREATE_DERIVATION`: Synchronizes authorization updates down to inheriting Derived Roles (`p_adjder`).
- `PRGN_1250_READ_AUTH_DATA` & `PRGN_1250_SAVE_AUTH_DATA`: Reads and restores authorization header statuses (`AGR_1250`).
- `PRGN_1251_READ_FIELD_VALUES` & `PRGN_1251_SAVE_FIELD_VALUES`: Restores Org variable pointers (`$VARBL`) in `AGR_1251`.
- `PRGN_1252_READ_ORG_LEVELS` & `PRGN_1252_SAVE_ORG_LEVELS`: Maintains Org Levels with template default `'-1'` (Master) and preserved/wildcarded child orgs.
- `PRGN_UPDATE_DATABASE`: Commits PFCG authorization buffers with full change documents.
- `PRGN_SET_ACTGROUP_TIMESTAMP`: Updates role modification timestamp.
- `SUPRN_DARK_MANIPULATE_PROFILE`: Compiles authorization profile in dark mode.
- `PRGN_CHECK_PROFILE_STATUS`: Verifies and detects non-GREEN profile LED status for recovery.

---

## 🚀 Deployment

```bash
npm run deploy:role:01
```
