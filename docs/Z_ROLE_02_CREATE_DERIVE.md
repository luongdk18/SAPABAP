# 🧬 Z_ROLE_02_CREATE_DERIVE: Batch Derived Role Creation

> **Source Code**: [`src/z_role_02_create_derive.prog.abap`](../src/z_role_02_create_derive.prog.abap)  
> **Companion Script**: [`scripts/convert_role_02_derive.py`](../scripts/convert_role_02_derive.py)  
> **Sample CSV**: [`excel-templates/converted/Template_Role_02_Derived_converted.csv`](../excel-templates/converted/Template_Role_02_Derived_converted.csv)

Automates the batch creation of **Derived Single Roles** from parent **Master Roles** directly from CSV data, links `PARENT_AGR`, inherits menus and authorizations, fills unmaintained open fields/orgs with `'*'` (or `'-1'` when `p_orgdef = 'X'`), and compiles runtime profiles to **GREEN**.

---

## 📌 Workflow

```
[ Input CSV: Master Role, Derived Role, Description ]
            │
            ▼  Upload via GUI_UPLOAD (UTF-8)
[ Validate Master Role in AGR_DEFINE & AGR_FLAGS ]
            │
    ┌───────┴────────────────────────┐
    ▼ (Master Role Valid)            ▼ (Master Invalid / Collective)
[ Check Derived Role Existence ]     [ Report Error: @0A@ [ERR] ]
    │
    ├─► Exists & p_upd = Space: Skip ➔ @09@ [WARN]
    ├─► Exists & p_upd = 'X'   : Synchronize ➔ @08@ [OK]
    └─► New Derived Role       :
          1. Create shell (PRGN_RFC_CREATE_AGR_MULTIPLE)
          2. Transfer auths (PRGN_RFC_CREATE_DERIVATION)
          3. Unmaintained Org Levels: '*' (if p_star='X') or '-1' (if p_orgdef='X')
          4. Background profile generation (SUPRN_DARK_MANIPULATE_PROFILE)
          5. Report Success ➔ @08@ [OK]
            │
            ▼
[ Interactive ALV Cockpit with Two-Way PFCG Navigation ]
```

---

## ⚙️ Key Technical Features

1. **Master Role Integrity Check**: Ensures the parent role exists and is NOT a collective role (`AGR_FLAGS-COLL_AGR = 'X'`).
2. **Clean Text Maintenance**: Preserves original description formatting while stripping automatic SAP boilerplate comments.
3. **Strict Org Level, Manual Object (Option A) & Variable Binding Safeguard**: When inheriting authorizations from the Master Role or updating existing derived roles, all existing maintained Organizational Levels in `AGR_1252` are strictly safeguarded and preserved. Master manual objects (`MODIFIED = 'U'`) are copied down from Master; **Derived-only manual objects** (whose `OBJECT` does **not** exist on Master) are snapshotted before derivation and restored afterwards (whenever an `OBJECT` exists on Master, Master wins 100%). In `AGR_1251`, rebindable Org Level fields are restored to their dynamic variable pointers (`$VARBL`, `MODIFIED = 'S'`, `NEU = 'O'`) while concrete decoupled `'G'/'M'/'U'` overrides and Manual (`'U'`) headers are strictly preserved.
4. **Force `*` on All Open Auths/Orgs (`p_star = 'X'`) & Optional `'-1'` Override (`p_orgdef`)**: By default, `p_star = 'X'` and `p_orgdef = ' '` — all open non-org authorizations (including **Manual `'U'` and critical fields** via the `fill_all_open_auth_fields` safety net if SAP `LSUPRNF31` skips them, keeping the `S_RFCACL` `RFC_SYSID`/`RFC_CLIENT`/`RFC_USER` exemption) and remaining unmaintained Org Levels default to `'*'` (after SAP standard `S_USER_VAL` checks, excluding critical `$RFC_*` variables) so Derived Roles immediately compile **100% GREEN**. If `p_orgdef = 'X'` is explicitly checked, unmaintained Org Levels default to `'-1'` instead.
5. **Idempotent Synchronization (`p_upd = 'X'`) & Orphaned Derived Role Warning**: Re-synchronizes auths from master roles when templates are updated without corrupting child organizational data, derived-only manual objects, or variable bindings.
   - **Standalone Conversion Guard (`p_conv`)**: if the target role already exists as a standalone single role, the row is rejected unless `p_conv = 'X'`, because derivation would replace its menu and authorizations. Simulation flags an allowed conversion as `WARN` (`CONVERSION`), and a change of master as `WARN` (`REPARENT`, naming the old master).
   - **Orphaned Role Warning (`ORPHAN`)**: for every Master Role in the CSV, flags any Derived role existing in SAP under that Master that is **not** present in the CSV (`@09@ [WARN]`) for manual review/deletion in PFCG (never auto-deletes).
6. **Two-Way Hotspot Navigation**: Clicking Derived Role or Master Role in ALV opens transaction `PFCG` directly for that role.

---

## 🎛️ Selection Screen

| Parameter | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `p_file` | `localfile` | Mandatory | Path to normalized CSV file |
| `p_test` | `checkbox` | `'X'` | Simulation mode (test run without writing to DB) |
| `p_upd` | `checkbox` | `'X'` | Update/synchronize existing derived roles |
| `p_adjust` | `checkbox` | `'X'` | Adjust authorization data during derivation transfer |
| `p_genprf` | `checkbox` | `'X'` | Automatically generate authorization profiles in dark mode |
| `p_star` | `checkbox` | `'X'` | **Fill All Open Auths/Orgs with `*`**: defaults all open non-org fields (including Manual `'U'` and critical fields, excluding `S_RFCACL` `RFC_SYSID`/`RFC_CLIENT`/`RFC_USER`) and unmaintained Org Levels (`AGR_1252`, when `p_orgdef = ' '`) to `'*'` after `S_USER_VAL` check |
| `p_orgdef` | `checkbox` | `Space` | Default unmaintained Org Levels to `'-1'` instead of `'*'` (preserves existing values) |
| `p_conv` | `checkbox` | `Space` | **Allow Standalone -> Derived**: permits converting an existing standalone single role (no `PARENT_AGR`) into a derived role. Its menu and authorizations are replaced by the master's and cannot be restored. When unchecked, such rows end in `ERROR` with no changes. |

---

## 📊 Status Codes in ALV & Excel

| Status Code | GUI Display | Meaning | Action Taken |
| :--- | :--- | :--- | :--- |
| **`@08@ [OK]`** | Green LED | Derived role created or updated/synchronized successfully | `CREATED` / `UPDATED` / `SIMULATE` |
| **`@09@ [WARN]`** | Yellow LED | Role skipped (`p_upd` unchecked), profile/description warning after create/update, or simulation warning | `CREATED` / `UPDATED` / `SKIPPED` / `SIMULATE` |
| **`@0A@ [ERR]`** | Red LED | Master role missing/collective, name > 30 chars, or BAPI/org-sync error | `ERROR` |

---

## 🔧 SAP Function Modules Used

- `PRGN_ACTIVITY_GROUP_ENQUEUE` & `PRGN_ACTIVITY_GROUP_DEQUEUE`: Explicit role locking across org/binding reconciliation (released before dark profile generation).
- `PRGN_CLEAR_BUFFER`: Clears internal `SAPLPRGN` global buffers before saves and on rollback.
- `PRGN_RFC_CREATE_AGR_MULTIPLE`: Creates derived role definition with `PARENT_AGR`.
- `PRGN_RFC_CREATE_DERIVATION`: Inherits menu and authorization data from master role.
- `PRGN_RFC_DELETE_DERIVATION`: Removes old derivation link prior to reparenting.
- `PRGN_RFC_CHANGE_TEXTS`: Synchronizes role descriptions and removes boilerplate comments.
- `PRGN_1252_READ_ORG_LEVELS` & `PRGN_1252_SAVE_ORG_LEVELS`: Reconciles and synchronizes Org Levels in `AGR_1252`.
- `PRGN_1251_READ_FIELD_VALUES` & `PRGN_1251_SAVE_FIELD_VALUES`: Ensures Org fields in `AGR_1251` are bound to `$VARBL` with Standard status (`MODIFIED = 'S'`).
- `PRGN_1250_READ_AUTH_DATA` & `PRGN_1250_SAVE_AUTH_DATA`: Ensures authorization headers in `AGR_1250` remain Standard (`MODIFIED = 'S'`).
- `PRGN_UPDATE_DATABASE`: Commits PFCG buffers to database with audit change logs.
- `SUPRN_DARK_MANIPULATE_PROFILE`: Generates runtime authorization profile.
- `PRGN_SET_ACTGROUP_TIMESTAMP`: Updates role modification timestamp.

---

## 🚀 Deployment

```bash
npm run deploy:role:02
```
