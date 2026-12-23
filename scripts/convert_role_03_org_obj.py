#!/usr/bin/env python3
"""
Convert Organizational Levels, Authorization Objects, and Activity fields from Excel matrix
into three separate flat CSV files for SAP Role upload.

Features:
- Reads consolidated role workbooks (Sheet 2: Derived role, Org, and Object data)
  or standalone matrix files.
- Column structure in Sheet 2:
  * Col 1: Master Role (Leading Role)
  * Col 2: Derived Role
  * Col 3: Derived Role Description
  * Col 4: Activity Field(s) (ACTVT, PS_ACTVT, or comma-separated) -> outputs <stem>_03c_Activity_converted.csv
  * Col 5+: Org Levels ($VARBL) & Auth Objects (Object-Field)
- Automatically classifies columns:
  * Organizational Levels (matched against Org_Levels.csv / SAP USORG) -> outputs <stem>_03a_Org_Levels_converted.csv
    - STRICT: Only assigned to Derived Roles (Col 2). Master Roles (Col 1) are NEVER updated with Org Levels.
  * Authorization Objects / Fields (matched against Object_Levels.csv)  -> outputs <stem>_03b_Auth_Objects_converted.csv
    - Assigned to BOTH Derived Roles (Col 2) AND Master Roles (Col 1).
  * Activity Fields (Col 4)                                            -> outputs <stem>_03c_Activity_converted.csv
    - Assigned to BOTH Derived Roles (Col 2) AND Master Roles (Col 1) for dedicated Activity upload.
- Strictly non-overlapping: Org values are maintained in AGR_1252 via Org Level variables ($VARBL)
  and are NEVER mixed into Object output (AGR_1251).
- Excludes TCode check (S_TCODE-TCD) as it is maintained via the role menu.
- Supports multi-object columns where one value applies to multiple objects (e.g. Person Responsible in C_PROJ_VNR and C_PRPS_VNR).

Output formats:
1. Org CSV (03a_Org_Levels):
   Col 1: Role (Derived Role ONLY)
   Col 2: Org_Level ($VARBL)
   Col 3: value-low
   Col 4: value-high
2. Object CSV (03b_Auth_Objects):
   Col 1: Role (Master Role & Derived Role)
   Col 2: object-field (e.g., F_BKPF_BUK-BUKRS)
   Col 3: value-low
   Col 4: value-high
3. Activity CSV (03c_Activity):
   Col 1: Role (Master Role & Derived Role)
   Col 2: Field (e.g., ACTVT, PS_ACTVT)
   Col 3: value-low
   Col 4: value-high

Outputs:
- <parent_dir>/converted/<stem>_03a_Org_Levels_converted.csv
- <parent_dir>/converted/<stem>_03b_Auth_Objects_converted.csv
- <parent_dir>/converted/<stem>_03c_Activity_converted.csv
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

# Minimal natural-language Excel header aliases -> SAP Field Name(s) ONLY.
# Classification (ORG vs OBJECT) and all $VARBL / Object-Field mappings are resolved
# 100% dynamically at runtime from excel-templates/Org_Levels.csv and Object_Levels.csv.
HEADER_FIELD_ALIASES = {
    'co area': ['KOKRS'],
    'purchasing org': ['EKORG'],
    'sales org': ['VKORG'],
    'plant / valuation area': ['WERKS'],
    'funds management area': ['FM_FIKRS'],
    'funds center authorization group': ['FM_AUTHGRC'],
    'warehouse number': ['LGNUM'],
    'release group': ['FRGGR'],
    'release code': ['FRGCO', 'FRGCD'],
    'project type': ['PS_PRART'],
    'person responsible': ['PS_VERNR'],
    'credit segment': ['UKM_SGMNT'],
}


def load_org_levels_reference(org_levels_path):
    """Loads Org_Levels.csv into (general_map, field_to_varbl, varbl_set)."""
    if not os.path.exists(org_levels_path):
        return {}, {}, set()

    mapping = {}
    field_to_varbl = {}
    varbl_set = set()
    try:
        with open(org_levels_path, 'r', encoding='utf-8-sig', errors='replace') as f:
            reader = csv.DictReader(f)
            for row in reader:
                varbl = row.get('Org Level Variable', '').strip().upper()
                desc = row.get('Org Level Description', '').strip().lower()
                fld = row.get('Field Name', '').strip().upper()

                if desc and varbl:
                    mapping[desc] = varbl
                if fld and varbl:
                    field_to_varbl[fld] = varbl
                    mapping[fld] = varbl
                    mapping[fld.lower()] = varbl
                    mapping[fld.lstrip('/')] = varbl
                if varbl:
                    varbl_set.add(varbl)
                    mapping[varbl] = varbl
                    mapping[varbl.lstrip('$')] = varbl
    except Exception as e:
        print(f"[WARN] Could not load Org_Levels.csv: {e}")

    return mapping, field_to_varbl, varbl_set


def load_object_levels_reference(obj_levels_path):
    """Loads Object_Levels.csv into lookup structures."""
    if not os.path.exists(obj_levels_path):
        return {}, {}, {}, {}

    pair_dict = {}
    object_fields_map = {}
    field_pairs_map = {}
    desc_dict = {}

    try:
        with open(obj_levels_path, 'r', encoding='utf-8-sig', errors='replace') as f:
            reader = csv.DictReader(f)
            for row in reader:
                pair = row.get('Object-Field', '').strip().upper()
                obj = row.get('Object', '').strip().upper()
                field = row.get('Field', '').strip().upper()
                fdesc = row.get('Field Description', '').strip()
                odesc = row.get('Object Description', '').strip()

                if pair:
                    pair_dict[pair] = (obj, field, fdesc, odesc)

                if obj:
                    if obj not in object_fields_map:
                        object_fields_map[obj] = []
                    object_fields_map[obj].append((field, fdesc, odesc, pair))

                if field and pair:
                    if field not in field_pairs_map:
                        field_pairs_map[field] = []
                    if pair not in field_pairs_map[field]:
                        field_pairs_map[field].append(pair)

                if fdesc and pair:
                    k_desc = fdesc.lower()
                    if k_desc not in desc_dict:
                        desc_dict[k_desc] = []
                    if pair not in desc_dict[k_desc]:
                        desc_dict[k_desc].append(pair)
    except Exception as e:
        print(f"[WARN] Could not load Object_Levels.csv: {e}")

    return pair_dict, object_fields_map, field_pairs_map, desc_dict


def classify_column(header_text, org_ref_map, obj_pairs, obj_fields_map, field_pairs_map, obj_desc_dict,
                    org_field_to_varbl=None, org_varbl_set=None):
    """
    Classifies an Excel column header as either:
      ('ORG', [varbl])
      ('OBJECT', [object_field_1, object_field_2, ...])
      ('SKIP_TCODE', 'S_TCODE-TCD')
      or None if unclassified.

    Guarantees strict non-overlapping classification:
    Org levels (SAP USORG / Org_Levels.csv) are NEVER routed to Object CSV.
    """
    raw = str(header_text or '').strip()
    if not raw:
        return None

    if org_field_to_varbl is None:
        org_field_to_varbl = {k: v for k, v in org_ref_map.items() if k.isupper() and not k.startswith('$')}
    if org_varbl_set is None:
        org_varbl_set = {v for v in org_ref_map.values() if v.startswith('$')}

    clean = raw.replace('\n', ' ').strip()
    clean_lower = clean.lower()
    stripped_paren = re.sub(r'\(.*?\)', '', clean).strip().lower()

    def _text_variants(text):
        """Returns exact lowercase text plus simple singular form (e.g. 'cost centers' -> 'cost center')."""
        t = text.strip().lower()
        out = [t] if t else []
        if len(t) > 3 and t.endswith('s') and not t.endswith('ss'):
            out.append(t[:-1])
        return out

    def _filter_non_org_pairs(pairs):
        non_org = []
        org_vars = []
        for p in pairs:
            fld_c = p.split('-', 1)[1].upper() if '-' in p else ''
            if fld_c in org_field_to_varbl:
                ov = org_field_to_varbl[fld_c]
                if ov not in org_vars:
                    org_vars.append(ov)
            else:
                if p not in non_org:
                    non_org.append(p)
        return non_org, org_vars

    def _resolve_fields_dynamically(field_names):
        """Resolves SAP field name(s) dynamically: Org_Levels.csv FIRST, then Object_Levels.csv."""
        org_vars = []
        obj_matches = []
        for fld in field_names:
            f_up = fld.strip().upper()
            if f_up in org_field_to_varbl:
                ov = org_field_to_varbl[f_up]
                if ov not in org_vars:
                    org_vars.append(ov)
            elif f_up in field_pairs_map:
                for p in field_pairs_map[f_up]:
                    if p not in obj_matches:
                        obj_matches.append(p)
        if org_vars:
            return ('ORG', org_vars)
        if obj_matches:
            return ('OBJECT', obj_matches)
        return None

    # =========================================================================
    # STEP 0: EXCLUDE TCODES (S_TCODE-TCD)
    # =========================================================================
    if any(k in clean_lower for k in ('s_tcode', 's_tcode-tcd', 'transaction code check')):
        return ('SKIP_TCODE', 'S_TCODE-TCD')

    # =========================================================================
    # STEP 1: DYNAMIC ORGANIZATIONAL LEVEL LOOKUP (100% from Org_Levels.csv)
    # =========================================================================
    # 1.1 Direct parenthesized variable in header, e.g., ($BUKRS), ($ERKRS), ($KOSTL), ($/SCWM/AREA)
    # Normalizes field-name typos like ($CEERKRS) -> $ERKRS via Org_Levels.csv;
    # if a field is removed from Org_Levels.csv on another SAP system, falls back dynamically to Object_Levels.csv
    m_var = re.search(r'\(\$([A-Za-z0-9_/]+)\)', raw)
    if m_var:
        token = m_var.group(1).upper()
        cand_var = f"${token}"
        if cand_var in org_varbl_set:
            return ('ORG', [cand_var])
        if token in org_field_to_varbl:
            return ('ORG', [org_field_to_varbl[token]])
        if token in field_pairs_map:
            return ('OBJECT', list(field_pairs_map[token]))
        return ('ORG', [cand_var])

    # 1.2 Standalone $VARBL in header (strictly validated against Org_Levels.csv)
    m_dollar = re.search(r'\$([A-Za-z0-9_/]+)', raw)
    if m_dollar:
        token = m_dollar.group(1).upper()
        cand_var = f"${token}"
        if cand_var in org_varbl_set:
            return ('ORG', [cand_var])
        if token in org_field_to_varbl:
            return ('ORG', [org_field_to_varbl[token]])

    # 1.3 Parenthesized field/variable token if present in Org_Levels.csv (e.g. (BUKRS), (KOSTL), (/SCWM/AREA))
    m_paren = re.search(r'\((.*?)\)', clean)
    if m_paren:
        inside = m_paren.group(1).strip()
        tokens = [t.strip().upper() for t in inside.split(',') if t.strip()]
        for t in tokens:
            t_clean = t.lstrip('$')
            if t in org_varbl_set:
                return ('ORG', [t])
            if t_clean in org_field_to_varbl:
                return ('ORG', [org_field_to_varbl[t_clean]])
            if t in org_ref_map:
                return ('ORG', [org_ref_map[t]])
            if t_clean in org_ref_map:
                return ('ORG', [org_ref_map[t_clean]])

    # 1.4 Org_Levels.csv descriptions, bare USORG field names, or $VARBL (with simple plural normalization)
    for base_txt in (stripped_paren, clean_lower):
        for cand_l in _text_variants(base_txt):
            cand_u = cand_l.upper()
            if cand_u in org_field_to_varbl:
                return ('ORG', [org_field_to_varbl[cand_u]])
            if cand_u in org_varbl_set:
                return ('ORG', [cand_u])
            if cand_l in org_ref_map:
                return ('ORG', [org_ref_map[cand_l]])

    # 1.5 Explicit OBJECT-FIELD in header whose field is in Org_Levels.csv (e.g. F_BKPF_BUK-BUKRS, K_CSKS-KOSTL)
    m_pair_std = re.search(r'([A-Za-z0-9_/]{3,10})[-:.]([A-Za-z0-9_/]{2,10})', raw)
    if m_pair_std:
        fld_part = m_pair_std.group(2).upper()
        if fld_part in org_field_to_varbl:
            return ('ORG', [org_field_to_varbl[fld_part]])

    # =========================================================================
    # STEP 2: DYNAMIC ALIAS & AUTHORIZATION OBJECT LOOKUP (Org_Levels.csv -> Object_Levels.csv)
    # =========================================================================
    # 2.1 Natural-language header aliases -> resolved dynamically against Org_Levels.csv first, then Object_Levels.csv
    for base_txt in (stripped_paren, clean_lower):
        for cand_l in _text_variants(base_txt):
            if cand_l in HEADER_FIELD_ALIASES:
                resolved = _resolve_fields_dynamically(HEADER_FIELD_ALIASES[cand_l])
                if resolved:
                    return resolved

    # 2.2 Parenthesized content: single or comma-separated OBJECT-FIELD, OBJECT, or FIELD tokens
    if m_paren:
        inside = m_paren.group(1).strip()
        tokens = [t.strip().upper() for t in inside.split(',') if t.strip()]
        matched_pairs = []

        for t in tokens:
            # Strip 'FIELD ' or 'FLD ' prefix if present, e.g. "FIELD PS_ACTVT" -> "PS_ACTVT"
            t_clean_fld = re.sub(r'^(FIELD|FLD)\s+', '', t)

            # Token is an explicit OBJECT-FIELD (e.g. F_BKPF_BUK-BUKRS or C_PROJ_VNR-PS_VERNR)
            if '-' in t_clean_fld or ':' in t_clean_fld or '.' in t_clean_fld:
                norm_pair = re.sub(r'[:.]', '-', t_clean_fld)
                fld_cand = norm_pair.split('-', 1)[1] if '-' in norm_pair else ''
                # Protect: If field belongs to Org_Levels.csv (USORG), redirect to Org Level
                if fld_cand in org_field_to_varbl:
                    return ('ORG', [org_field_to_varbl[fld_cand]])
                matched_pairs.append(norm_pair)
                continue

            # Token is a direct USORG field name (e.g. "FIELD KOSTL")
            if t_clean_fld in org_field_to_varbl:
                return ('ORG', [org_field_to_varbl[t_clean_fld]])

            # Token is an OBJECT name (e.g. K_KEKO, C_PROJ_VNR, C_PRPS_VNR)
            if t_clean_fld in obj_fields_map:
                fields = obj_fields_map[t_clean_fld]
                chosen = None
                # First check if field description or field name matches header
                for fld, fdesc, odesc, p in fields:
                    if fdesc.lower() in clean_lower or fld.lower() in clean_lower:
                        chosen = p
                        break
                if not chosen:
                    # If header mentions activity/actvt, pick ACTVT field
                    if 'activity' in clean_lower or 'actvt' in clean_lower:
                        actvt_flds = [p for f, d, o, p in fields if 'actvt' in f.lower()]
                        chosen = actvt_flds[0] if actvt_flds else fields[0][3]
                    else:
                        # Pick non-ACTVT, non-org field first
                        non_actvt = [p for f, d, o, p in fields
                                     if 'actvt' not in f.lower() and f.upper() not in org_field_to_varbl]
                        if not non_actvt:
                            non_actvt = [p for f, d, o, p in fields if 'actvt' not in f.lower()]
                        chosen = non_actvt[0] if non_actvt else fields[0][3]
                if chosen and chosen not in matched_pairs:
                    matched_pairs.append(chosen)

            # Token is a FIELD name (e.g. FRGGR, FRGCO, LGORT, AUFART, PS_ACTVT)
            # Match ALL objects in Object_Levels.csv containing this field
            if t_clean_fld in field_pairs_map:
                for p in field_pairs_map[t_clean_fld]:
                    if p not in matched_pairs:
                        matched_pairs.append(p)

        if matched_pairs:
            non_org, org_vars = _filter_non_org_pairs(matched_pairs)
            if non_org:
                return ('OBJECT', non_org)
            if org_vars:
                return ('ORG', org_vars)

    # 2.3 Standalone OBJECT-FIELD in header (also accepts custom/unlisted OBJECT-FIELD syntax)
    if m_pair_std:
        obj_part = m_pair_std.group(1).upper()
        fld_part = m_pair_std.group(2).upper()
        if fld_part in org_field_to_varbl:
            return ('ORG', [org_field_to_varbl[fld_part]])
        pair = f"{obj_part}-{fld_part}"
        if pair in obj_pairs:
            return ('OBJECT', [pair])
        if obj_part != 'S_TCODE' and re.match(r'^[A-Z0-9_/]{2,10}-[A-Z0-9_/]{2,10}$', pair) \
           and (pair.strip() == clean.upper() or re.search(rf'(?:^|\s){re.escape(pair)}(?:\s|$)', clean.upper())):
            return ('OBJECT', [pair])

    # 2.4 Object_Levels.csv field description dictionary (with simple plural normalization)
    for base_txt in (stripped_paren, clean_lower):
        for desc_key in _text_variants(base_txt):
            if desc_key in obj_desc_dict:
                non_org, org_vars = _filter_non_org_pairs(obj_desc_dict[desc_key])
                if non_org:
                    return ('OBJECT', non_org)
                if org_vars:
                    return ('ORG', org_vars)

    # 2.5 Bare non-org FIELD name in header (e.g. LGORT, AUFART, BUPLA, FRGGR)
    for base_txt in (stripped_paren, clean_lower):
        cand_u = base_txt.upper()
        if cand_u in field_pairs_map:
            non_org, org_vars = _filter_non_org_pairs(field_pairs_map[cand_u])
            if non_org:
                return ('OBJECT', non_org)
            if org_vars:
                return ('ORG', org_vars)

    return None


def _format_cell_token(v, field_name=None):
    """
    Formats an individual token: normalizes space quotes and applies SAP domain conversion exit rules:
    - Space in quotes: ' ' or " " -> "' '"
    - PS_VERNR / Person Responsible: NUMC 8 -> zfill(8) (e.g. 30 -> 00000030)
    - PRCTR / Profit Center ($PRCTR): CHAR 10 with ALPHA conversion exit -> zfill(10) (e.g. 10000100 -> 0010000100)
    - KOSTL / Cost Center: CHAR 10 with ALPHA conversion exit -> zfill(10)
    """
    v = str(v).strip()
    # Normalize space quotes: if user has ' ' or " " or '  '
    if re.match(r"^['\"][\s]*['\"]$", v):
        return "' '"
    
    fn_upper = str(field_name or '').upper()

    # Check if PS_VERNR padding is needed (NUMC 8)
    if any(k in fn_upper for k in ('VERNR', 'PERSON RESPONSIBLE')):
        if v.isdigit() and len(v) < 8:
            return v.zfill(8)

    # Check if PRCTR / Profit Center padding is needed (CHAR 10, Conversion Exit ALPHA)
    if any(k in fn_upper for k in ('PRCTR', 'PROFIT CENTER', '$PRCTR')):
        if v.isdigit() and len(v) < 10:
            return v.zfill(10)

    # Check if KOSTL / Cost Center padding is needed (CHAR 10, Conversion Exit ALPHA)
    if any(k in fn_upper for k in ('KOSTL', 'COST CENTER', '$KOSTL')):
        if v.isdigit() and len(v) < 10:
            return v.zfill(10)

    return v


def parse_low_high_values(raw_val, field_name=None):
    """
    Parses cell content into pairs of (value-low, value-high).
    Preserves leading zeros and guarantees data integrity.

    Rules:
    - Preserves exact ' ' if string is literally ' ' or " ' ".
    - Semicolons (;), commas (,), and newlines (\n) separate distinct values.
    - Ranges are ONLY denoted by ' - ' or ':' or an explicit numeric range '1000-2000'.
    - Special SAP value `' '` (a space in quotes) is preserved as ("' '", "").
    - If field_name is PS_VERNR (or Person Responsible) and value is numeric with length < 8,
      it is zero-padded to 8 digits (e.g. 30 -> 00000030, 80 -> 00000080).
    """
    if raw_val is None:
        return []
    s = str(raw_val).strip()
    if not s or s.lower() in ('none', 'n/a', '-'):
        return []

    # Normalize space quotes directly if the whole cell is ' '
    if re.match(r"^['\"][\s]*['\"]$", s):
        return [("' '", '')]

    # Replace newlines with semicolon
    normalized = s.replace('\r\n', ';').replace('\n', ';').replace('\r', ';')

    # Split by semicolon first
    raw_tokens = [t.strip() for t in normalized.split(';') if t.strip() and t.strip().lower() not in ('none', 'n/a', '-')]
    if not raw_tokens:
        return []

    # For each token, check if it contains comma-separated values (e.g. '03, F4')
    # BUT do not split if within quotes
    split_tokens = []
    for tok in raw_tokens:
        if ',' in tok and not (tok.startswith("'") and tok.endswith("'")):
            comma_parts = [p.strip() for p in tok.split(',') if p.strip()]
            split_tokens.extend(comma_parts)
        else:
            split_tokens.append(tok)

    results = []
    for t in split_tokens:
        # Check range with ' - '
        if ' - ' in t:
            parts = [p.strip() for p in t.split(' - ') if p.strip()]
            if len(parts) == 2:
                v1 = _format_cell_token(parts[0], field_name)
                v2 = _format_cell_token(parts[1], field_name)
                results.append((v1, v2))
                continue
        # Check range with ':'
        elif ':' in t:
            parts = [p.strip() for p in t.split(':') if p.strip()]
            if len(parts) == 2:
                v1 = _format_cell_token(parts[0], field_name)
                v2 = _format_cell_token(parts[1], field_name)
                results.append((v1, v2))
                continue

        # Check numeric hyphen range without spaces: e.g. 1000-2000
        m_rng = re.match(r'^([0-9]+)\s*-\s*([0-9]+)$', t)
        if m_rng:
            v1 = _format_cell_token(m_rng.group(1), field_name)
            v2 = _format_cell_token(m_rng.group(2), field_name)
            results.append((v1, v2))
            continue

        # Single value
        v = _format_cell_token(t, field_name)
        results.append((v, ''))

    return results


def convert_role_03_org_obj(input_path, output_dir=None):
    """
    Reads an Excel file and converts Organizational levels, Authorization Objects, and Activity fields
    into three separate flat CSV files:
      - <stem>_03a_Org_Levels_converted.csv (Role, Org_Level, value-low, value-high) -> for AGR_1252 (Derived Roles ONLY)
      - <stem>_03b_Auth_Objects_converted.csv (Role, object-field, value-low, value-high) -> for AGR_1251 (Master & Derived Roles)
      - <stem>_03c_Activity_converted.csv (Role, Field, value-low, value-high) -> Dedicated Activity upload (Master & Derived Roles)
    """
    if not os.path.splitext(input_path)[1]:
        input_path = input_path + ".xlsx"

    if not os.path.exists(input_path):
        print(f"[ERROR] Input file not found: {input_path}")
        return False

    base_name = os.path.basename(input_path)
    stem, _ = os.path.splitext(base_name)

    # Resolve output directory
    if output_dir is None:
        dir_name = os.path.dirname(input_path) or "."
        output_dir = os.path.join(dir_name, "converted")
    os.makedirs(output_dir, exist_ok=True)

    # Determine output file stems
    clean_stem = re.sub(r'_(03[abcC]?_)?(org|object|obj|activity|actvt).*$', '', stem, flags=re.IGNORECASE)
    if not clean_stem.endswith('_Role') and stem.endswith('_Role'):
        clean_stem = stem
    elif not clean_stem:
        clean_stem = stem

    out_org_path = os.path.join(output_dir, f"{clean_stem}_03a_Org_Levels_converted.csv")
    out_obj_path = os.path.join(output_dir, f"{clean_stem}_03b_Auth_Objects_converted.csv")
    out_act_path = os.path.join(output_dir, f"{clean_stem}_03c_Activity_converted.csv")

    # Load Reference Dictionaries (resolve from CWD or repo root)
    repo_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    org_ref_path = os.path.join("excel-templates", "Org_Levels.csv")
    if not os.path.exists(org_ref_path):
        org_ref_path = os.path.join(repo_root, "excel-templates", "Org_Levels.csv")
    obj_ref_path = os.path.join("excel-templates", "Object_Levels.csv")
    if not os.path.exists(obj_ref_path):
        obj_ref_path = os.path.join(repo_root, "excel-templates", "Object_Levels.csv")

    org_ref_map, org_field_to_varbl, org_varbl_set = load_org_levels_reference(org_ref_path)
    obj_pairs, obj_fields_map, field_pairs_map, obj_desc_dict = load_object_levels_reference(obj_ref_path)

    # Load Workbook
    try:
        wb_in = openpyxl.load_workbook(input_path, data_only=True)
    except Exception as e:
        print(f"[ERROR] Could not read Excel workbook '{input_path}': {e}")
        return False

    # Sheet Selection:
    # Prefer sheet containing 'derive' first (for consolidated workbooks),
    # then 'org'/'object' (for standalone files), then Sheet 2 (Index 1) or Sheet 1.
    is_consolidated = not any(k in stem.lower() for k in ('_01_', '_02_', '_03_', '_04_', '_master', '_derive', '_org', '_object', '_composite'))

    target_sheet = None
    for name in wb_in.sheetnames:
        if 'derive' in name.strip().lower():
            target_sheet = wb_in[name]
            break
    if target_sheet is None:
        for name in wb_in.sheetnames:
            low = name.strip().lower()
            if any(k in low for k in ('org', 'object')):
                target_sheet = wb_in[name]
                break
    if target_sheet is not None:
        print(f"[INFO] Using sheet: '{target_sheet.title}' for Derived Role & Org/Object data.")
    elif is_consolidated and len(wb_in.sheetnames) >= 2:
        target_sheet = wb_in.worksheets[1]
        print(f"[INFO] Consolidated file: Using Sheet 2 (Index 1): '{target_sheet.title}' for Derived Role & Org/Object data.")
    else:
        target_sheet = wb_in.worksheets[0] if wb_in.worksheets else wb_in.active
        print(f"[INFO] Processing sheet: '{target_sheet.title}'")

    ws = target_sheet

    def _looks_like_role_id(val):
        s = str(val or '').strip()
        if not s or len(s) > 30 or ' ' in s:
            return False
        if s.lower() in ('none', 'n/a', '-', 'master', 'leading', 'role', 'derived'):
            return False
        return bool(re.match(r'^[A-Za-z0-9_:/-]+$', s))

    # Build merged-cell lookup for Master/Derived columns
    merged_lookup = {}
    for m_range in ws.merged_cells.ranges:
        top_val = ws.cell(m_range.min_row, m_range.min_col).value
        if top_val is not None and str(top_val).strip():
            for mr in range(m_range.min_row, m_range.max_row + 1):
                for mc in range(m_range.min_col, m_range.max_col + 1):
                    merged_lookup[(mr, mc)] = top_val

    # Detect Columns dynamically (supports ALL role prefixes: LR*, DR*, CR*, FR*, Z_*, etc.):
    # Consolidated Sheet 2 Layout:
    # Col 1 = Master Role
    # Col 2 = Derived Role
    # Col 3 = Derived Role Description
    # Col 4 = Specific Activity field (ACTVT, PS_ACTVT, or comma-separated) if present
    # Col 5+ = Org Levels & Auth Objects (or Col 4+ if Col 4 is not Activity)
    header_row = 1
    col_master = None
    col_derived = None
    col_actvt = None
    act_fields = []
    data_start_col = 4

    h1 = str(ws.cell(header_row, 1).value or '').strip().lower()
    h2 = str(ws.cell(header_row, 2).value or '').strip().lower()
    h3 = str(ws.cell(header_row, 3).value or '').strip().lower()
    h4_raw = str(ws.cell(header_row, 4).value or '').strip()

    # Check if Col 2 itself classifies as Activity/Org/Object (standalone 1-column role file)
    h2_is_actvt = bool(re.search(r'\b(ACTVT|PS_ACTVT)\b', h2, re.IGNORECASE))
    h2_class = classify_column(
        ws.cell(header_row, 2).value, org_ref_map, obj_pairs, obj_fields_map, field_pairs_map, obj_desc_dict,
        org_field_to_varbl=org_field_to_varbl, org_varbl_set=org_varbl_set
    ) if h2 and not any(k in h2 for k in ('derive', 'role')) else None

    if any(k in h1 for k in ('master', 'leading', 'parent')) or 'derive' in h2 or 'desc' in h3:
        col_master = 1
        col_derived = 2
    elif h2_is_actvt or (h2_class is not None):
        col_master = None
        col_derived = 1
        data_start_col = 2
    else:
        # Check sample rows (handles blank Col 1-3 header cells as in Template_Role.xlsx)
        sample_pairs = 0
        sample_col3_desc = 0
        for r in range(2, min(ws.max_row + 1, 15)):
            c1v = ws.cell(r, 1).value
            if (c1v is None or not str(c1v).strip()) and (r, 1) in merged_lookup:
                c1v = merged_lookup[(r, 1)]
            c2v = ws.cell(r, 2).value
            c3v = ws.cell(r, 3).value
            if _looks_like_role_id(c2v):
                if _looks_like_role_id(c1v) or (c3v is not None and ' ' in str(c3v).strip()):
                    sample_pairs += 1
            if c3v is not None and ' ' in str(c3v).strip():
                sample_col3_desc += 1

        if sample_pairs > 0 or sample_col3_desc > 0 or is_consolidated or ws.max_column >= 4:
            col_master = 1
            col_derived = 2
        else:
            col_master = None
            col_derived = 1
            data_start_col = 2

    if col_derived == 2:
        # Check if Col 4 is Activity field (e.g. ACTVT, PS_ACTVT, or comma-separated)
        if re.search(r'\b(ACTVT|PS_ACTVT)\b', h4_raw, re.IGNORECASE):
            col_actvt = 4
            clean_h4 = h4_raw.replace('\n', ' ').strip()
            for tok in re.split(r'[,;]+', clean_h4):
                tok_clean = tok.strip().upper()
                m_act = re.search(r'(PS_ACTVT|ACTVT)', tok_clean)
                if m_act:
                    field_name = m_act.group(1)
                    if field_name not in act_fields:
                        act_fields.append(field_name)
            data_start_col = 5
            print(f"[INFO] Col 4 is Activity column with field(s): {', '.join(act_fields)}")
        else:
            data_start_col = 4
    elif col_derived == 1 and h2_is_actvt:
        col_actvt = 2
        clean_h2 = str(ws.cell(header_row, 2).value or '').replace('\n', ' ').strip()
        for tok in re.split(r'[,;]+', clean_h2):
            m_act = re.search(r'(PS_ACTVT|ACTVT)', tok.strip().upper())
            if m_act and m_act.group(1) not in act_fields:
                act_fields.append(m_act.group(1))
        data_start_col = 3
        print(f"[INFO] Col 2 is Activity column with field(s): {', '.join(act_fields)}")

    print(f"[INFO] Master col: {col_master}, Derived col: {col_derived}, Activity col: {col_actvt} ({act_fields}), Org/Obj data start: Col {data_start_col}")

    # Classify Columns
    classified_cols = []
    unclassified_cols = []
    org_col_count = 0
    obj_col_count = 0

    for c in range(data_start_col, ws.max_column + 1):
        h_val = ws.cell(header_row, c).value
        if h_val is None:
            continue
        h_text = str(h_val).strip()
        if not h_text:
            continue

        kind_info = classify_column(
            h_text, org_ref_map, obj_pairs, obj_fields_map, field_pairs_map, obj_desc_dict,
            org_field_to_varbl=org_field_to_varbl, org_varbl_set=org_varbl_set
        )
        if kind_info:
            kind, idents = kind_info
            if kind == 'SKIP_TCODE':
                print(f"[INFO] Col {c:2d}: '{h_text}' (S_TCODE-TCD) -> Skipped from authorization convert (managed via Menu).")
                continue

            classified_cols.append((c, kind, idents, h_text))
            if kind == 'ORG':
                org_col_count += len(idents)
            elif kind == 'OBJECT':
                obj_col_count += len(idents)
                for p_id in idents:
                    if p_id not in obj_pairs:
                        print(f"[INFO] Col {c:2d}: Custom/unlisted OBJECT-FIELD accepted -> {p_id}")
        else:
            clean_skip = h_text.replace('\n', ' ')
            unclassified_cols.append(f"Col {c} ('{clean_skip}')")
            print(f"[WARN] Col {c:2d} '{clean_skip}' could not be classified as Org Level or Authorization Object. Skipped.")

    print(f"[INFO] Classification summary: {org_col_count} Org Level mappings, {obj_col_count} Auth Object/Field mappings.")
    for c, kind, idents, h_text in classified_cols:
        clean_name = h_text.replace('\n', ' ')
        ident_str = ', '.join(idents)
        print(f"  - Col {c:2d}: [{kind:6s}] {clean_name:35s} -> {ident_str}")

    # Process Data Rows (Derived Roles ONLY for 03a/03b/03c; blank cells reset to '*')
    org_rows = []
    org_seen = set()
    derived_org_has_value = {}

    obj_rows = []
    obj_seen = set()
    obj_concrete_keys = set()  # (derived_role, obj_field) with >=1 non-blank value
    obj_blank_keys = []        # preserve order for blank -> '*' fallback

    act_rows = []
    act_seen = set()
    derived_act_has_value = {}

    derived_order = []
    derived_seen_set = set()
    current_master = None

    for r in range(header_row + 1, ws.max_row + 1):
        # Master Role (Col 1) - track only for merged-cell context, NEVER emit into 03b/03c!
        if col_master is not None:
            m_val = ws.cell(r, col_master).value
            if (m_val is None or not str(m_val).strip()) and (r, col_master) in merged_lookup:
                m_val = merged_lookup[(r, col_master)]
            if m_val is not None and str(m_val).strip() and str(m_val).strip().lower() not in ('none', 'master', 'leading', 'leading role', 'master role'):
                current_master = str(m_val).strip()

        # Derived Role (Col 2, or Col 1 in standalone mode) — NEVER carry-forward across unmerged blank rows!
        d_val = ws.cell(r, col_derived).value
        if (d_val is None or not str(d_val).strip()) and (r, col_derived) in merged_lookup:
            d_val = merged_lookup[(r, col_derived)]
        d_str = str(d_val).strip() if d_val is not None else ''
        if not d_str or d_str.lower() in ('none', 'role', 'derived role', 'role name', 'n/a', '-'):
            continue

        current_derived = d_str
        if current_derived not in derived_seen_set:
            derived_seen_set.add(current_derived)
            derived_order.append(current_derived)
            derived_org_has_value[current_derived] = False
            derived_act_has_value[current_derived] = False

        # -------------------------------------------------------------
        # 1. Process Activity Field (e.g. ACTVT, PS_ACTVT) — Derived ONLY
        # -------------------------------------------------------------
        if col_actvt and act_fields:
            val_act_cell = ws.cell(r, col_actvt).value
            if val_act_cell is not None:
                if isinstance(val_act_cell, float) and val_act_cell.is_integer():
                    raw_act_val = str(int(val_act_cell))
                else:
                    raw_act_val = str(val_act_cell).strip()

                if raw_act_val and raw_act_val.lower() not in ('none', 'n/a', '-'):
                    for fld in act_fields:
                        act_pairs = parse_low_high_values(raw_act_val, field_name=fld)
                        if act_pairs:
                            derived_act_has_value[current_derived] = True
                        for v_low, v_high in act_pairs:
                            tup_der = (current_derived, fld, v_low, v_high)
                            if tup_der not in act_seen:
                                act_seen.add(tup_der)
                                act_rows.append([current_derived, fld, v_low, v_high])

        # -------------------------------------------------------------
        # 2. Process Classified Columns (Org Levels & Auth Objects) — Derived ONLY
        # -------------------------------------------------------------
        for c, kind, idents, h_text in classified_cols:
            val_cell = ws.cell(r, c).value
            raw_val = ''
            if val_cell is not None:
                if isinstance(val_cell, float) and val_cell.is_integer():
                    raw_val = str(int(val_cell))
                else:
                    raw_val = str(val_cell).strip()

            is_blank = (not raw_val or raw_val.lower() in ('none', 'n/a', '-'))

            if kind == 'ORG':
                if not is_blank:
                    full_context = f"{h_text} {' '.join(idents)}"
                    pairs = parse_low_high_values(raw_val, field_name=full_context)
                    if pairs:
                        derived_org_has_value[current_derived] = True
                    for varbl in idents:
                        for v_low, v_high in pairs:
                            tup_org = (current_derived, varbl, v_low, v_high)
                            if tup_org not in org_seen:
                                org_seen.add(tup_org)
                                org_rows.append([current_derived, varbl, v_low, v_high])

            elif kind == 'OBJECT':
                if is_blank:
                    for obj_field in idents:
                        key_of = (current_derived, obj_field)
                        if key_of not in obj_blank_keys:
                            obj_blank_keys.append(key_of)
                else:
                    full_context = f"{h_text} {' '.join(idents)}"
                    pairs = parse_low_high_values(raw_val, field_name=full_context)
                    if not pairs:
                        for obj_field in idents:
                            key_of = (current_derived, obj_field)
                            if key_of not in obj_blank_keys:
                                obj_blank_keys.append(key_of)
                    else:
                        for obj_field in idents:
                            obj_concrete_keys.add((current_derived, obj_field))
                            for v_low, v_high in pairs:
                                tup_der = (current_derived, obj_field, v_low, v_high)
                                if tup_der not in obj_seen:
                                    obj_seen.add(tup_der)
                                    obj_rows.append([current_derived, obj_field, v_low, v_high])

    # Apply Decision 1(A) blank-cell resets to '*':
    # 1) Org Levels: if a Derived role has ALL Org columns blank (and >=1 Org column exists), emit $ALL='*'
    if org_col_count > 0:
        for d_role in derived_order:
            if not derived_org_has_value.get(d_role, False):
                org_rows.append([d_role, '$ALL', '*', ''])

    # 2) Object Levels: emit '*' for any (derived_role, obj_field) that had NO concrete value across all rows
    for d_role, obj_field in obj_blank_keys:
        if (d_role, obj_field) not in obj_concrete_keys:
            tup_rst = (d_role, obj_field, '*', '')
            if tup_rst not in obj_seen:
                obj_seen.add(tup_rst)
                obj_rows.append([d_role, obj_field, '*', ''])

    # 3) Activity Fields: if Activity column exists and Derived role has NO Activity value, emit '*'
    if col_actvt and act_fields:
        for d_role in derived_order:
            if not derived_act_has_value.get(d_role, False):
                for fld in act_fields:
                    tup_act_rst = (d_role, fld, '*', '')
                    if tup_act_rst not in act_seen:
                        act_seen.add(tup_act_rst)
                        act_rows.append([d_role, fld, '*', ''])

    if unclassified_cols:
        print(f"[WARN] {len(unclassified_cols)} unclassified column(s) were SKIPPED: {', '.join(unclassified_cols)}")

    # 1. Write Org CSV (AGR_1252)
    org_roles = {row[0] for row in org_rows}
    try:
        with open(out_org_path, 'w', newline='', encoding='utf-8-sig') as f:
            writer = csv.writer(f)
            writer.writerow(["Role", "Org_Level", "value-low", "value-high"])
            writer.writerows(org_rows)
        print(f"[OK] Wrote Org Levels CSV   : {out_org_path} ({len(org_rows)} rows across {len(org_roles)} roles)")
    except Exception as e:
        print(f"[ERROR] Could not write Org Levels CSV '{out_org_path}': {e}")
        return False

    # 2. Write Object CSV (AGR_1251)
    obj_roles = {row[0] for row in obj_rows}
    try:
        with open(out_obj_path, 'w', newline='', encoding='utf-8-sig') as f:
            writer = csv.writer(f)
            writer.writerow(["Role", "object-field", "value-low", "value-high"])
            writer.writerows(obj_rows)
        print(f"[OK] Wrote Auth Objects CSV: {out_obj_path} ({len(obj_rows)} rows across {len(obj_roles)} roles)")
    except Exception as e:
        print(f"[ERROR] Could not write Auth Objects CSV '{out_obj_path}': {e}")
        return False

    # 3. Write Activity CSV (Dedicated Upload File)
    act_roles = {row[0] for row in act_rows}
    try:
        with open(out_act_path, 'w', newline='', encoding='utf-8-sig') as f:
            writer = csv.writer(f)
            writer.writerow(["Role", "Field", "value-low", "value-high"])
            writer.writerows(act_rows)
        print(f"[OK] Wrote Activity CSV     : {out_act_path} ({len(act_rows)} rows across {len(act_roles)} roles)")
    except Exception as e:
        print(f"[ERROR] Could not write Activity CSV '{out_act_path}': {e}")
        return False

    return True


# --- CLI Entrypoint ---
if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] in ('-h', '--help'):
        print("Usage: python scripts/convert_role_03_org_obj.py [path_to_excel_file]")
        print("Example: python scripts/convert_role_03_org_obj.py excel-working/FICO_Role.xlsx")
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
        # Default lookup in excel-working: prioritize consolidated *Role.xlsx, include remaining legacy
        working_consolidated = [f for f in glob.glob(os.path.join("excel-working", "*Role*.xlsx"))
                                if not os.path.basename(f).startswith('~$')
                                and not any(k in os.path.basename(f) for k in ('_01_', '_02_', '_03_', '_04_', '_converted'))]
        working_legacy = [f for f in glob.glob(os.path.join("excel-working", "*_03_*.xlsx"))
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
            tpl_legacy = [f for f in glob.glob(os.path.join("excel-templates", "*_03_*.xlsx"))
                          if not os.path.basename(f).startswith('~$')]
            tpl_stems = {re.sub(r'_?Role.*$', '', os.path.basename(f), flags=re.I).upper() for f in tpl_consolidated}
            filtered_tpl = [f for f in tpl_legacy if re.sub(r'_?Role.*$', '', os.path.basename(f), flags=re.I).upper() not in tpl_stems]

            unique_templates = sorted(tpl_consolidated + filtered_tpl)
            if unique_templates:
                target_files = unique_templates
            else:
                target_files = ["Template_Role.xlsx"]

    if not target_files:
        print("[ERROR] No input file provided or found in default locations.")
        print("Usage: python scripts/convert_role_03_org_obj.py <path_to_excel_file>")
        sys.exit(1)

    success = True
    for tf in target_files:
        print(f"\n==================================================")
        print(f"[RUNNING] Converting Org & Object Levels: {tf}")
        print(f"==================================================")
        if not convert_role_03_org_obj(tf):
            success = False

    if not success:
        sys.exit(1)
