# SAP ABAP Security & Standard Architecture Rules

> **Applies to**: Entire repository (`<PROJECT_ROOT>`)  
> **Target Systems**: SAP S/4HANA / SAP ECC / SAP NetWeaver  
> **Mandatory Policy**: Strict compliance with SAP Enterprise Architecture and Basis/Security Audit Standards.

---

## 🧩 0. Agent Skills Discovery & Index

Before planning or executing any repository task, AI agents **MUST** inspect `.agent/skills/` and read the applicable skill file(s) whenever a task matches the trigger conditions below:

| Skill | Path | Trigger Conditions |
| :--- | :--- | :--- |
| `public-repo-sanitization` | `.agent/skills/00_public-repo-sanitization.md` | Authoring, reviewing, or committing any ABAP code, scripts, configuration examples, or documentation to ensure zero hardcoded customer/company data, real domains, Transport Request numbers, internal IPs, user IDs, or system IDs. |
| `sap-security-api-guidelines` | `.agent/skills/01_sap-security-api-guidelines.md` | Authoring, updating, or debugging ABAP code that interacts with SAP roles (`PFCG`), authorization objects, organizational levels, user accounts, or role assignments. |
| `mcp-token-optimization` | `.agent/skills/02_mcp-token-optimization.md` | Configuring SAP MCP servers (`sapkb` primary / `@mcp-abap-adt` backup failback), querying live SAP objects/DDIC, or deploying ABAP programs/classes to minimize LLM token overhead and tool round-trips. |

### SAP MCP Server Priority (Primary vs. Backup/Failback)
- **Primary (Default)**: Use the **`sapkb`** MCP server by default for all interactive SAP operations (ABAP source reads, DDIC inspection, syntax/ATC/unit-test checks, KB/capability lookup, diagnostics, and patching).
- **Backup / Failback**: Retain **`@mcp-abap-adt`** (`sap-adt-sapabap`) and local CLI deploy scripts (`scripts/deploy.js`, `scripts/deploy_class.js`) as a **backup/failback** when `sapkb` is unavailable, fails, does not cover a specific operation, or is explicitly requested.
- **Credential Hygiene**: Keep MCP server URLs, Bearer tokens, and SAP credentials strictly in local untracked config (`~/.gemini/config/mcp_config.json`, `.sap.env`, `.agent/plugins/`). Never commit them into the repository.

---

## 🚫 1. STRICT PROHIBITION: Zero Direct Database Updates

Under **NO circumstances** shall any ABAP program or script perform direct OpenSQL modifications (`UPDATE`, `INSERT INTO`, `MODIFY`, `DELETE FROM`) on standard SAP tables.

### Prohibited Standard Tables Include (but are not limited to):
- **Role & Authorization Tables**: `AGR_DEFINE`, `AGR_TEXTS`, `AGR_1250`, `AGR_1251`, `AGR_1252`, `AGR_AGRS`, `AGR_USERS`, `AGR_FLAGS`, `AGR_HIER`, `AGR_TCODES`, `AGR_BUFFI`.
- **User Master Tables**: `USR02`, `USR21`, `UST04`, `USRAUTH`, `USRBF2`, `USR04`.
- **Address & Master Tables**: `ADRP`, `ADCP`, `ADR6`, `DEVCLASS`, `TSTC`.

### Why Direct DB Modifications Are Forbidden:
1. **Bypasses Enqueue Locks**: Causes database deadlock and race conditions with concurrent transactions (`PFCG`, `SU01`).
2. **Missing Change Documents**: Fails to trigger `PRGN_CHANGEDOCUMENT_WRITE` or `S_USER_CHG`, violating SOX, ISO 27001, and SAP security compliance audits.
3. **Broken PFCG Consistency**: PFCG internal buffers, timestamp indices, and profile compilation status flags become out-of-sync or corrupted.
4. **Transport Failures**: Direct DB updates bypass automatic recording into Transport Requests (`TRKORR`).

---

## ✅ 2. MANDATORY USE: Standard SAP BAPIs & Function Modules

All business logic involving users, roles, authorizations, organizational levels, and profiles must exclusively use official SAP APIs and Function Modules (primarily from packages `S_PROFGEN`, `S_USER_API`, and `SUSR`).

### Standard API Mapping Matrix

| Business Requirement | Standard Function Module / BAPI | Replaces OpenSQL |
| :--- | :--- | :--- |
| **Role Descriptions & Texts** | `PRGN_RFC_CHANGE_TEXTS` | `UPDATE agr_texts`, `DELETE FROM agr_texts` |
| **Role Inheritance & Definition** | `PRGN_RFC_CREATE_DERIVATION`, `PRGN_RFC_DELETE_DERIVATION` | `UPDATE agr_define SET parent_agr = ...` |
| **Authorization Objects & Fields** | `PRGN_1251_READ_FIELD_VALUES`<br>`PRGN_1251_SAVE_FIELD_VALUES` | `UPDATE agr_1251`, `MODIFY agr_1251` |
| **Organizational Levels** | `PRGN_1252_READ_ORG_LEVELS`<br>`PRGN_1252_SAVE_ORG_LEVELS` | `UPDATE agr_1252 SET low = ...` |
| **Create Single/Composite Roles** | `PRGN_RFC_CREATE_AGR_MULTIPLE` | `INSERT INTO agr_define` |
| **Assign Single Roles to Composite** | `PRGN_RFC_ADD_AGRS_TO_COLL_AGR`, `PRGN_RFC_DEL_AGRS_IN_COLL_AGR` | `INSERT/DELETE agr_agrs` |
| **SU24 Auth Merge & Profile Gen** | `SUPRN_AUTH_DATA_IN_EXP_MODE` (merge `'M'`), `SUPRN_DARK_MANIPULATE_PROFILE` (`rebuild_auth_data = space`) | Manual merge / profile DB generation |
| **Commit PFCG Changes** | `PRGN_UPDATE_DATABASE` + `COMMIT WORK AND WAIT` | Raw DB commit |
| **Role Timestamp & Invalidation** | `PRGN_SET_ACTGROUP_TIMESTAMP`, `PRGN_SET_MENU_TIMESTAMP`, `PRGN_SET_PROFILE_TIMESTAMP` | Direct timestamp update |
| **User Creation & Maintenance** | `BAPI_USER_CREATE1`, `BAPI_USER_CHANGE` | `INSERT/UPDATE USR02`, `USR21` |
| **User Role Assignment** | `BAPI_USER_ACTGROUPS_ASSIGN` | `INSERT/UPDATE AGR_USERS` |
| **Password Generation** | `SUSR_GENERATE_PASSWORD` | Hardcoded or direct password hash |

---

## 🔒 3. Transaction Lifecycle Best Practices

1. **Locking (Enqueue / Dequeue)**:
   - For role authorization manipulation, enqueue the role using `PRGN_ACTIVITY_GROUP_ENQUEUE` with `chk_setting = space` (avoiding spurious SCC4/TR recording on read-only/unchanged roles; enforce SCC4 changeability upfront via `PRGN_CHK_CLIENT_CUST_SETTING`).
   - **Important**: Always call `PRGN_ACTIVITY_GROUP_DEQUEUE` before invoking `PRGN_RFC_*` FMs (which acquire their own lock) and after any `PRGN_UPDATE_DATABASE` / `COMMIT WORK` (which releases `_scope = '2'` locks at the kernel level). For `SUPRN_DARK_MANIPULATE_PROFILE`, wrap it with `PRGN_ACTIVITY_GROUP_ENQUEUE( chk_setting = space )` before and `PRGN_ACTIVITY_GROUP_DEQUEUE` after (matching SAP's standard `PRGN_AUTO_GENERATE_PROFILE_NEW`).
2. **Database Updates**:
   - Always call `PRGN_UPDATE_DATABASE` followed by `COMMIT WORK AND WAIT` after PFCG save FMs (`PRGN_1250_SAVE_AUTH_DATA`, `PRGN_1251_SAVE_FIELD_VALUES`, `PRGN_1252_SAVE_ORG_LEVELS`).
   - For BAPIs (`BAPI_USER_*`), always call `BAPI_TRANSACTION_COMMIT` with `WAIT = 'X'`.
3. **Simulation Mode**:
   - Every program must support `p_test` simulation mode (`p_test = 'X'`), validating all business rules without committing data.

---

## 🛡️ 4. MANDATORY RULE: Zero Sensitive, Personal, Company, Organization, or System Data

> **STRICT ENFORCEMENT**: This repository is designed as a **public open-source repository**. Under **NO circumstances** shall any ABAP code, comment, docstring, script, Excel template, CSV example, documentation, or commit message contain personal, proprietary, organization-specific, or internal system data.

### Forbidden Data Categories (Zero Tolerance):
1. **Personal Data (Dữ liệu cá nhân)**:
   - Never include real person names, real employee IDs, real personal/corporate email addresses, real phone numbers, real SAP user accounts (`USR02-BNAME`), or local OS user paths (`C:\Users\<real_user>`, `/Users/<real_user>`).
   - Always use generic personas: `JOHND`, `JANES`, `ALEXJ`, `MICHAELB`, `'John Doe'`, `'Jane Smith'`, `user@example.com`, `+84 999 999 999`.
2. **Company, Organization & Project-Specific Identifiers (Tên công ty, tổ chức, mã dự án đặc thù)**:
   - Never hardcode real enterprise/subsidiary names (`ACME CORP`, `<COMPANY_NAME>`), real SAP company codes (`BUKRS`), controlling areas (`KOKRS`), plants (`WERKS`), operating concerns (`ERKRS`), or client-specific role naming conventions/prefixes from real projects.
   - Always use standard generic SAP IDES-style placeholders (`1000`, `2000`, `Z_FI_PERIOD_CONTROL_1000`, `Z_MM_PURCHASER_1000`).
   - Selection screen parameters like `p_comp` must be left **blank by default** with F4 Search Help from `USCOMPANY`.
3. **System Names, SIDs, Clients, Hosts, IPs & Transport Requests (Tên hệ thống, SID, IP, Domain, TR)**:
   - Never write real SAP System IDs (SIDs), actual SAP client numbers, internal server hostnames, private/corporate IP addresses, internal domains (`.corp`, `.local`, `.internal`), VPN/reverse-proxy URLs, or real Transport Request numbers (`[A-Z0-9]{3}K9[0-9]{5}`).
   - Use `<TRANSPORT_REQUEST>` or `$TMP`, `<SID>`, `<CLIENT>`, `https://<your-sap-domain>/reset`, and RFC 2606 example domains (`example.com`).
4. **Credentials, Secrets & Real Exports**:
   - Never commit `.sap.env`, `.env`, `excel-working/`, API tokens, basic-auth headers, or production/UAT data exports.
5. **Mandatory Pre-Commit Verification Gate (BẮT BUỘC KIỂM TRA CẢ CODE LẪN COMMIT COMMENT)**:
   - Whenever ANY file, comment, doc, or script is created or modified, AI agents and developers **MUST** verify both the repository files AND the Git commit message/description before every `git commit` or `git push`:
     ```bash
     python scripts/check_sanitization.py --message "<your_commit_message>"
     ```
     (or `npm run check:sanitization`).
   - Commit messages/comments MUST NEVER mention real customer/company names, real employee names, project abbreviations, server hostnames, SIDs, client numbers, IPs, internal domains, or Transport Request numbers.
   - If **any** violation is reported in either files or commit comments, the commit/push is **strictly blocked** until 100% of findings are sanitized and the script exits with code `0`.
6. **Documentation Accuracy**:
   - Documentation must always accurately reflect the current ABAP program logic. When features or parameters are removed or altered, documentation must be updated immediately.

