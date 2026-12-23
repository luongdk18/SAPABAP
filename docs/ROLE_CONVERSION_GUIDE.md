# 🔄 Preprocessing Excel Matrices to CSV for ABAP Automation

> Complete guide on converting business authorization and user matrices from Excel (`.xlsx`) to normalized CSV format ready for SAP batch upload.

---

## 📌 Pipeline Overview

```
[ Excel Business Matrices ]
(excel-working/*.xlsx or excel-templates/*.xlsx)
            │
            ▼  python scripts/convert_*.py (or npm run convert:all)
[ Normalized Flat CSV Files ]
(excel-working/converted/*.csv or excel-templates/converted/*.csv)
            │
            ▼  SAP GUI Upload (GUI_UPLOAD / UTF-8 with BOM)
[ Modular ABAP Utilities ]
(Z_ROLE_01..04, Z_USER_01..02 Cockpits)
```

### Universal Rules across all Converters
1. **Indicator Flags**: Case-insensitive `Y`, `y`, `X`, `x` mark assignments.
2. **Output Location**: Saved into `<parent_dir>/converted/<stem>_converted.csv`.
3. **Encoding**: UTF-8 with BOM (`utf-8-sig`) for native SAP GUI diacritic support (Vietnamese accents).
4. **Data Isolation**: Files in `excel-working/` and `excel-working/converted/` are protected by `.gitignore`.

---

## 🚀 Quick Execution via npm

| Command | Executes | Input Candidate Priority |
| :--- | :--- | :--- |
| `npm run convert:role:01` | `convert_role_01_master.py` | `excel-working/*_Role.xlsx` (Sheet 1) ➔ `excel-templates/` |
| `npm run convert:role:02` | `convert_role_02_derive.py` | `excel-working/*_Role.xlsx` (Sheet 2) ➔ `excel-templates/` |
| `npm run convert:role:03` | `convert_role_03_org_obj.py`| `excel-working/*_Role.xlsx` (Sheet 2) ➔ `excel-templates/` |
| `npm run convert:role:04` | `convert_role_04_composite.py` | `excel-working/*_Role.xlsx` (Sheet 3) ➔ `excel-templates/` |
| `npm run convert:role:all` | *All 4 Role Converters* | All role matrices in working directory |
| `npm run convert:user:01` | `convert_user_01_create.py` | `excel-working/User_01_Create.xlsx` ➔ `excel-templates/` |
| `npm run convert:user:02` | `convert_user_02_assign.py` | `excel-working/User_02_Assign.xlsx` ➔ `excel-templates/` |
| `npm run convert:user:all` | *Both User Converters* | All user matrices in working directory |
| `npm run convert:all` | *All 6 Converters* | Complete batch preprocessing |
| `npm run templates:generate` | `create_templates.py` | Regenerates sample files in `excel-templates/converted/` |

---

## 1. Master Roles (`convert_role_01_master.py`)

- **Sheet Selection**: Prefers sheet names containing `leading` or `master`, falling back to Sheet 1.
- **Input**: Matrix with Roles in columns (Row 1: Description, Row 2: Role Name) and TCodes in rows. Preserves exact description spacing and deduplicates `(Role, TCode)` pairs.
- **Dynamic Detection**: Automatically scans row 3+ to identify the TCode column (handles column shifts between FICO, PS, MM) and finds role columns.
- **Empty Roles**: Roles without `X`/`Y` flags are assigned `TCode = 'N/A'`.
- **Target ABAP**: `Z_ROLE_01_CREATE_MASTER`
- **Output CSV Columns**:
  ```csv
  Role Name,Role Description,TCode
  Z_FI_PERIOD_CONTROL,GL Period Control,OB52
  Z_FI_GL_REPORTS_EMPTY,Custom Reporting (No TCodes),N/A
  ```

---

## 2. Derived Roles Mapping (`convert_role_02_derive.py`)

- **Sheet Selection**: Prefers sheet names containing `derive`, falling back to Sheet 2.
- **Input**: Tabular list with Master Role, Derived Role, and Derived Role Description.
- **Header & Merge Support**: Automatically matches columns containing `master`/`leading`/`parent`, `derive`, and `desc`, resolves merged Master Role cells, carries forward `Master Role` for grouped rows, preserves exact description spacing, and deduplicates pairs.
- **Target ABAP**: `Z_ROLE_02_CREATE_DERIVE`
- **Output CSV Columns**:
  ```csv
  Master Role,Derived Role,Derived Role Description
  Z_FI_MASTER_GL,Z_FI_DRV_GL_1000,GL Accounting - Company Code 1000
  ```

---

## 3. Organizational Levels, Authorization Objects & Activities (`convert_role_03_org_obj.py`)

Reads the Derived Roles sheet of the consolidated role workbook (works with **all** role naming prefixes — never restricted to specific prefixes) and splits columns into **three strictly Derived-only, non-overlapping flat CSV files** (keeping Master Roles clean; blank cells emit reset-to-`*` entries):

### 3a. Organizational Levels (`*_03a_Org_Levels_converted.csv`)
- **Purpose**: Batch maintenance of SAP Organizational Level variables in table `AGR_1252` via report `Z_ROLE_03A_UPDATE_ORG` (**Derived Roles only**). If a Derived role has **all** Org columns blank (and the sheet has >=1 Org column), emits sentinel row `<role>,$ALL,*,` so `Z_ROLE_03A_UPDATE_ORG` resets all non-`$RFC_*` org levels to `'*'`.
- **Classification**: Matches against all 57 SAP `USORG` Org Level definitions in [`excel-templates/Org_Levels.csv`](../excel-templates/Org_Levels.csv) (e.g., Company Code ➔ `$BUKRS`, Plant ➔ `$WERKS`, Controlling Area ➔ `$KOKRS`, Cost Center ➔ `$KOSTL`, Operating Concern ➔ `$ERKRS`, Purchasing Org ➔ `$EKORG`, Funds Center Auth Group ➔ `$FM_AUTHGRC`).
- **Target ABAP**: `Z_ROLE_03A_UPDATE_ORG`
- **Output CSV Format** (4 columns: `Role,Org_Level,value-low,value-high`):
  ```csv
  Role,Org_Level,value-low,value-high
  Z_FI_DRV_GL_1000,$BUKRS,1000,
  Z_FI_DRV_GL_1000,$KOKRS,1000,
  Z_FI_DRV_GL_1000,$KOSTL,1000*,
  ```

### 3b. Authorization Objects & Fields (`*_03b_Auth_Objects_converted.csv`)
- **Purpose**: Batch maintenance of non-org authorization objects & fields in table `AGR_1251` (e.g., Order Type, Asset Class, Segment, Business Place, Credit Segment, Costing Variant, Storage Location, Release Group/Code) via report `Z_ROLE_03B_UPDATE_OBJECT` (**Derived Roles only**).
- **Classification**: Resolves non-Org headers against [`excel-templates/Object_Levels.csv`](../excel-templates/Object_Levels.csv) (13,457 SAP standard object-field pairs) and also accepts valid standalone custom `OBJECT-FIELD` syntax (e.g., `Z_OBJ-FIELD`). Blank cells emit `*` so cleared Excel values reset the field on SAP to `'*'` (roles without that object skip silently). Supports multi-object expansion (e.g. Person Responsible in `C_PROJ_VNR` & `C_PRPS_VNR`). Unclassified columns are prominently summarized as `[WARN]`.
- **Target ABAP**: `Z_ROLE_03B_UPDATE_OBJECT`
- **Strict Boundary**: If a field belongs to Org Levels (`USORG`, e.g. `BUKRS`, `WERKS`, `KOSTL`, `PRCTR`, `FM_AUTHGRC`), it is NEVER output here. TCode checks (`S_TCODE-TCD`) are excluded (maintained via Menu).
- **Value Parsing & Data Integrity**: Single values have empty `value-high`. Ranges (`LOW - HIGH`, `00000000-00000080`) and pairs (`00000000; 00000080`) are placed in `value-low` and `value-high` on a single row, strictly preserving leading zeros.
- **Output CSV Format** (4 columns: `Role,object-field,value-low,value-high`):
  ```csv
  Role,object-field,value-low,value-high
  Z_FI_PERIOD_CONTROL_1000,F_FAGL_SEG-SEGMENT,*,
  Z_FI_PERIOD_CONTROL_1000,K_ORDER-AUFART,*,
  Z_FI_JOURNAL_POST_1000,C_PROJ_VNR-PS_VERNR,00000000,00000080
  ```

### 3c. Authorization Activity Fields (`*_03c_Activity_converted.csv` -> `Z_ROLE_03C_UPDATE_ACTIVITY`)
- **Purpose**: Mass maintenance and overwrite of Activity fields (`ACTVT`, `PS_ACTVT`) across authorization objects in **Derived Roles only** via report `Z_ROLE_03C_UPDATE_ACTIVITY`. When a Derived role leaves the Activity column blank in Excel, emits `*` so `Z_ROLE_03C_UPDATE_ACTIVITY` resets it to `'*'`.
- **Target ABAP**: `Z_ROLE_03C_UPDATE_ACTIVITY` ([`docs/Z_ROLE_03C_UPDATE_ACTIVITY.md`](Z_ROLE_03C_UPDATE_ACTIVITY.md))
- **Output CSV Format** (4 columns: `Role,Field,value-low,value-high`):
  ```csv
  Role Name,Field,Value-Low,Value-High
  Z_FI_GL_MASTER_MAINT_1000,ACTVT,03,
  Z_FI_GL_MASTER_MAINT_1000,ACTVT,08,
  Z_PS_PROJECT_MAINT_1000,PS_ACTVT,*,
  ```

---

## 4. Composite Roles (`convert_role_04_composite.py`)

- **Sheet Selection & Dynamic Layout**: Prefers sheet names containing `composite`, falling back to Sheet 3; dynamically detects the Single Role column, `Role Description` row, `Role Name` row, and data start row (handles banner/extra rows) and deduplicates pairs.
- **Cross-Sheet Validation (`convert_role.py`)**: After converting all 4 steps, warns if any Derived row references a missing Master role or any Composite role marks a member role missing from both Master and Derived sheets.

- **Input**: Matrix with Composite Roles in columns (Row 1: Description, Row 2: Composite Role ID) and Member Single Roles in Column 1.
- **Empty Composite Roles**: Roles with no assigned members produce a row with `Single Role = 'N/A'`.
- **Target ABAP**: `Z_ROLE_04_CREATE_COMPOSITE`
- **Output CSV Columns**:
  ```csv
  Composite Role Name,Composite Role Description,Single Role
  CR_FI_ACCOUNTANT_1000,Chief Accountant - Entity 1000,Z_FI_DRV_GL_1000
  CR_FI_EMPTY_ROLE,Placeholder Role Without Members,N/A
  ```

---

## 5. User Creation (`convert_user_01_create.py`)

- **Input**: User roster containing Full Name, Email, Phone, Department, Function.
- **Key Transformations**:
  - **Username**: Extracted from Email prefix before `@` (uppercase, max 12 chars).
  - **Initial Password**: Excluded from CSV for security; dynamically generated by ABAP program `Z_USER_01_CREATE` (via `SUSR_GENERATE_PASSWORD` / SAP policy compliant generator) and displayed in the ALV cockpit.
  - **Email Address**: Normalized to **lowercase** (`email.lower()`).
  - **Spam Prevention Directive**: If a row contains `"Không gán mail gốc tránh spam"`, the `Email` column is automatically left empty (`""`) to prevent spamming mailbox while preserving username generation and role assignment.
  - **Phone Number**: Normalized to `(<CountryCode>)<Number>` **without `+` sign** (e.g. `(84)999999999`) for native SAP compatibility.
  - **Full Name**: Cleaned for direct mapping into `BAPIADDR3-LASTNAME`.
- **Target ABAP**: `Z_USER_01_CREATE`
- **Output CSV Columns** (6 columns):
  ```csv
  Username,Full Name,Email,Phone No.,Department,Function
  JOHND,John Doe,johnd@example.com,(84)999999999,Finance,Finance Manager
  ```

---

## 6. User Role Assignment (`convert_user_02_assign.py`)

- **Input**: Assignment matrix with Usernames in Column 1 and Roles in Row 1.
- **Filtering**: Extracts all cells marked with `Y`, `y`, `X`, `x` into flat row pairs.
- **Empty Users**: Users without any role assignments produce `Role = 'N/A'`.
- **Target ABAP**: `Z_USER_02_ASSIGN_ROLE`
- **Output CSV Columns**:
  ```csv
  Username,Role
  JOHND,CR_FI_ACCOUNTANT_1000
  JOHND,CR_COMMON
  EMPTY_USER,N/A
  ```

---

## 7. Consolidated User Conversion (`convert_user.py` / `User.xlsx` / `Template_User.xlsx`)

- **Single Master Command**: `npm run convert:user` or `python scripts/convert_user.py`
- **Capability**: Reads a single unified Excel spreadsheet (such as `excel-working/User.xlsx` or `excel-templates/Template_User.xlsx`) containing user demographics and role assignment columns side-by-side, and generates **both** required CSV upload files in a single pass:
  1. `{stem}_01_Create_converted.csv`: User Master Data for `Z_USER_01_CREATE` (7 columns: `Username,Full Name,Email,Phone No.,Department,Function,Initial Password`).
  2. `{stem}_02_Assign_converted.csv`: User Role Assignments for `Z_USER_02_ASSIGN_ROLE` (2 columns: `Username,Role`).
- **Automatic Default Selection**: Priority searches `excel-working/User.xlsx`, then `excel-templates/Template_User.xlsx`.
