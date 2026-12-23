#!/usr/bin/env python3
"""
Convert Composite Roles Matrix Excel file to flat row format for SAP upload.
Filters member Single Roles where cell value is marked with an indicator ('Y', 'y', 'X', 'x').
If a composite role (column) has no indicator values, generates 1 row with Single Role = 'N/A'.

Output columns:
1. Composite Role Name
2. Composite Role Description
3. Single Role

Output:
- <filename>_converted.csv (UTF-8 with BOM for SAP GUI import)

Usage:
    python scripts/convert_role_04_composite.py [input_excel_file]

Example:
    python scripts/convert_role_04_composite.py excel-templates/Template_Role_04_Composite.xlsx
    -> Outputs: excel-templates/converted/Template_Role_04_Composite_converted.csv
"""

import os
import sys
import csv
import glob
import re
import openpyxl

# --- Safe Console Output on Windows ---
if hasattr(sys.stdout, 'reconfigure'):
    sys.stdout.reconfigure(encoding='utf-8', errors='replace')


def convert_role_04_composite(input_path, output_dir=None):
    """
    Reads Composite Role matrix Excel file and converts to flat CSV format.
    Row 1: Composite Role Description (preserves exact spacing)
    Row 2: Composite Role Name
    Row 3+: Derived Roles (Column 1) and indicator flags ('Y', 'y', 'X', 'x') (Columns 2..N)
    Output is saved to <parent_dir>/converted/ by default.
    """
    # --- Path & File Resolution ---
    if not os.path.splitext(input_path)[1]:
        input_path = input_path + ".xlsx"

    if not os.path.exists(input_path):
        print(f"[ERROR] Input file not found: {input_path}")
        return False

    base_name = os.path.basename(input_path)
    stem, _ = os.path.splitext(base_name)

    if not stem.endswith("_04_Composite"):
        out_csv_name = f"{stem}_04_Composite_converted.csv"
    else:
        out_csv_name = f"{stem}_converted.csv"

    if output_dir is None:
        dir_name = os.path.dirname(input_path) or "."
        output_dir = os.path.join(dir_name, "converted")

    if output_dir.endswith('.csv'):
        out_csv_path = output_dir
        if os.path.dirname(out_csv_path):
            os.makedirs(os.path.dirname(out_csv_path), exist_ok=True)
    else:
        os.makedirs(output_dir, exist_ok=True)
        out_csv_path = os.path.join(output_dir, out_csv_name)

    # --- Load Workbook ---
    try:
        wb_in = openpyxl.load_workbook(input_path, data_only=True)
    except Exception as e:
        print(f"[ERROR] Could not read Excel workbook '{input_path}': {e}")
        return False

    # Locate target sheet: prefer sheet matching 'composite' first,
    # then fallback to Sheet 3 (Index 2) for consolidated workbooks or Sheet 1 (Index 0).
    is_consolidated = not any(k in stem.lower() for k in ('_01_', '_02_', '_03_', '_04_', '_master', '_derive', '_org', '_object', '_composite'))

    target_sheet = None
    for name in wb_in.sheetnames:
        if 'composite' in name.strip().lower():
            target_sheet = wb_in[name]
            break

    if target_sheet is not None:
        print(f"[INFO] Using sheet: '{target_sheet.title}' for Composite Role data.")
    elif is_consolidated and len(wb_in.sheetnames) >= 3:
        target_sheet = wb_in.worksheets[2]
        print(f"[INFO] Consolidated file: Using Sheet 3 (Index 2): '{target_sheet.title}' for Composite Role data.")
    else:
        target_sheet = wb_in.worksheets[0] if wb_in.worksheets else wb_in.active
        print(f"[INFO] Using sheet: '{target_sheet.title}'.")

    ws = target_sheet

    def _is_comp_ind(v):
        if v is None:
            return True
        return str(v).strip().upper() in ('Y', 'X', '0', '1', 'YES', 'NO', '', 'N/A', '-')

    # --- Dynamically Detect Single Role Column & Header Rows (handles banner/extra rows) ---
    header_labels = {
        'single role', 'derived role', 'single role / composite', 'role', 'role name',
        'composite role', 'composite role name', 'description', 'role description',
    }
    best_sgl_col = 1
    max_sgl_count = 0
    for c in range(1, ws.max_column + 1):
        c_cnt = sum(
            1 for r in range(3, ws.max_row + 1)
            if ws.cell(r, c).value is not None and not _is_comp_ind(ws.cell(r, c).value)
        )
        if c_cnt > max_sgl_count:
            max_sgl_count = c_cnt
            best_sgl_col = c

    data_start_row = 3
    for r in range(2, min(ws.max_row + 1, 15)):
        s_val = ws.cell(r, best_sgl_col).value
        s_str = str(s_val or '').strip()
        if not s_str or s_str.lower() in header_labels:
            continue
        all_other_ind = all(
            _is_comp_ind(ws.cell(r, c).value)
            for c in range(1, ws.max_column + 1)
            if c != best_sgl_col
        )
        if all_other_ind:
            data_start_row = r
            break

    non_empty_hdr_rows = []
    for r in range(data_start_row - 1, 0, -1):
        has_hdr = any(
            ws.cell(r, c).value is not None and str(ws.cell(r, c).value).strip()
            for c in range(1, ws.max_column + 1)
            if c != best_sgl_col
        )
        if has_hdr:
            non_empty_hdr_rows.append(r)

    role_name_row = non_empty_hdr_rows[0] if len(non_empty_hdr_rows) >= 1 else 2
    role_desc_row = non_empty_hdr_rows[1] if len(non_empty_hdr_rows) >= 2 else (role_name_row - 1 if role_name_row > 1 else None)

    print(f"[INFO] Layout detected: Desc=Row {role_desc_row}, RoleName=Row {role_name_row}, Data=Row {data_start_row}+, SingleRole=Col {best_sgl_col}.")

    roles_flat = []
    seen_comp_sgl = set()
    roles_with_derived = 0
    roles_without_derived = 0
    no_flag_role_names = []

    # --- Matrix Scanning & Flag Filtering ('Y', 'y', 'X', 'x') ---
    for col in range(1, ws.max_column + 1):
        if col == best_sgl_col:
            continue
        cell_desc_val = ws.cell(role_desc_row, col).value if role_desc_row else None
        role_desc = (str(cell_desc_val).replace('\r\n', ' ').replace('\n', ' ').replace('\r', ' ')
                     if cell_desc_val is not None else '')
        role_name = str(ws.cell(role_name_row, col).value or '').strip()

        if not role_name or role_name.lower() in header_labels:
            continue

        found_flag = False
        for row in range(data_start_row, ws.max_row + 1):
            derived_role = str(ws.cell(row, best_sgl_col).value or '').strip()
            val = str(ws.cell(row, col).value or '').strip().upper()

            # Filter criteria: accepts Y, y, X, x
            if val in ('Y', 'X') and derived_role:
                cs_key = (role_name.upper(), derived_role.upper())
                if cs_key not in seen_comp_sgl:
                    seen_comp_sgl.add(cs_key)
                    roles_flat.append({
                        'role_name': role_name,
                        'role_desc': role_desc,
                        'derived_role': derived_role
                    })
                found_flag = True

        # If no indicator ('Y'/'X') was found for this role column, create 1 fallback row with Derived Role = 'N/A'
        if not found_flag:
            roles_flat.append({
                'role_name': role_name,
                'role_desc': role_desc,
                'derived_role': 'N/A'
            })
            roles_without_derived += 1
            no_flag_role_names.append(role_name)
        else:
            roles_with_derived += 1

    # --- CSV Export (UTF-8 with BOM) ---
    try:
        with open(out_csv_path, 'w', newline='', encoding='utf-8-sig') as f:
            writer = csv.writer(f)
            writer.writerow(["Composite Role Name", "Composite Role Description", "Single Role"])
            for item in roles_flat:
                writer.writerow([item['role_name'], item['role_desc'], item['derived_role']])
    except PermissionError:
        print(f"[ERROR] Permission denied when writing to '{out_csv_path}'. Please close the file in Excel and try again.")
        return False

    # --- Execution Summary ---
    total_roles = roles_with_derived + roles_without_derived
    print(f"\n--- Execution Summary ---")
    print(f"[OK] Input File       : {input_path}")
    print(f"[OK] Total Roles      : {total_roles} ({roles_with_derived} with Derived Roles, {roles_without_derived} set to 'N/A')")
    if no_flag_role_names:
        print(f"[INFO] Empty Roles    : {', '.join(no_flag_role_names)} -> assigned 'N/A'")
    print(f"[OK] Output CSV       : {out_csv_path} ({len(roles_flat)} data rows)")
    return True


# Compatibility alias
convert_role_composite_excel = convert_role_04_composite


# --- CLI Entrypoint ---
if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] in ('-h', '--help'):
        print("Usage: python scripts/convert_role_04_composite.py [path_to_excel_file]")
        print("Example: python scripts/convert_role_04_composite.py excel-templates/Template_Role_04_Composite.xlsx")
        sys.exit(0)

    target_files = []

    if len(sys.argv) > 1:
        for arg in sys.argv[1:]:
            matches = [m for m in glob.glob(arg) if not os.path.basename(m).startswith('~$')]
            if matches:
                target_files.extend(matches)
            elif not os.path.basename(arg).startswith('~$'):
                target_files.append(arg)
    else:
        # Default candidates lookup in working and template directories
        # Prioritize consolidated *Role*.xlsx, fallback to legacy *_04_Composite.xlsx
        working_consolidated = [f for f in glob.glob(os.path.join("excel-working", "*Role*.xlsx"))
                                if not os.path.basename(f).startswith('~$')
                                and not any(k in os.path.basename(f) for k in ('_01_', '_02_', '_03_', '_04_', '_converted'))]
        working_legacy = [f for f in glob.glob(os.path.join("excel-working", "*_04_Composite*.xlsx"))
                          if not os.path.basename(f).startswith('~$')]
        
        consolidated_stems = {re.sub(r'_?Role.*$', '', os.path.basename(f), flags=re.I).upper() for f in working_consolidated}
        filtered_legacy = [f for f in working_legacy if re.sub(r'_?Role.*$', '', os.path.basename(f), flags=re.I).upper() not in consolidated_stems]
        
        unique_working = sorted(working_consolidated + filtered_legacy)
        
        if unique_working:
            target_files = unique_working
        else:
            tpl_consolidated = [f for f in glob.glob(os.path.join("excel-templates", "*Role*.xlsx"))
                                if not os.path.basename(f).startswith('~$')
                                and not any(k in os.path.basename(f) for k in ('_01_', '_02_', '_03_', '_04_', '_converted'))]
            tpl_legacy = [f for f in glob.glob(os.path.join("excel-templates", "*_04_Composite*.xlsx"))
                          if not os.path.basename(f).startswith('~$')]
            tpl_stems = {re.sub(r'_?Role.*$', '', os.path.basename(f), flags=re.I).upper() for f in tpl_consolidated}
            filtered_tpl = [f for f in tpl_legacy if re.sub(r'_?Role.*$', '', os.path.basename(f), flags=re.I).upper() not in tpl_stems]
            
            unique_templates = sorted(tpl_consolidated + filtered_tpl)
            if unique_templates:
                target_files = unique_templates
            else:
                target_files = ["Template_Role_04_Composite.xlsx"]

    if not target_files:
        print("[ERROR] No input file provided or found in default locations.")
        print("Usage: python scripts/convert_role_04_composite.py <path_to_excel_file>")
        print("Example: python scripts/convert_role_04_composite.py excel-working/MM_Role_04_Composite.xlsx")
        sys.exit(1)

    success = True
    for tf in target_files:
        print(f"\n==================================================")
        print(f"[RUNNING] Converting Composite Role: {tf}")
        print(f"==================================================")
        if not convert_role_04_composite(tf):
            success = False

    if not success:
        sys.exit(1)
