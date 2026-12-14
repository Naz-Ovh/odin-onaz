// MSI table population: properties, directories, components, features,
// files, registry entries, CLI PATH, shortcuts, icons/UI DLL, and upgrades.
package pack_windows

import "core:fmt"
import "core:strings"
import pack "onaz:pack/core"

@(require_results)
populate_properties :: proc(t: []Msi_Table, info: pack.App_Info, opts: Windows_Options, items: []Prepared_File, display_ver, product_code: string) -> pack.Error {
	own_key := eff_own_reg_key(info, opts)
	pub := info.publisher if len(info.publisher) > 0 else info.name
	summary := info.summary if len(info.summary) > 0 else info.name

	props := [?][2]string{
		{"ProductName", info.name},
		{"ProductVersion", info.version},
		{"FDMVERSION", display_ver},
		{"FDMREGKEY", own_key},
		{"Manufacturer", pub},
		{"ProductCode", product_code},
		{"UpgradeCode", opts.upgrade_code},
		{"ProductLanguage", "1033"},
		{"ALLUSERS", "2"},
		{"MSIINSTALLPERUSER", "1"},
		{"FDMSCOPE", "user"},
		{"DESKTOPSHORTCUT", "1"},
		{"LAUNCHAPP", "1"},
		{"ARPPRODUCTICON", "app.ico"},
		{"ARPNOMODIFY", "1"},
		{"ARPCOMMENTS", summary},
		{"DefaultUIFont", "UiText"},
		{"ErrorDialog", "ErrorDlg"},
		{"SecureCustomProperties", "DESKTOPSHORTCUT;FDMDIR;FDMEMBEDDED;FDMSCOPE;LAUNCHAPP;NEWERFOUND;OLDAPPEXE;OLDERFOUND"},
		{"MSIRESTARTMANAGERCONTROL", "DisableShutdown"},
		{"MSIFASTINSTALL", "1"},
		{"REBOOT", "ReallySuppress"},
	}
	for kv in props {
		if err := add_row(t, "Property", msi_s(kv[0]), msi_s(kv[1])); err != .None {
			return err
		}
	}
	for kv in opts.extra_properties {
		if len(kv.name) > 0 && len(kv.value) > 0 {
			if err := add_row(t, "Property", msi_s(kv.name), msi_s(kv.value)); err != .None {
				return err
			}
		}
	}
	if opts.test_mode {
		if err := add_row(t, "Property", msi_s("FDMTEST"), msi_s("1")); err != .None {
			return err
		}
	}

	feats := effective_features(opts)
	for f in feats {
		cb := eff_feature_prop(f)
		if f.default_on {
			if err := add_row(t, "Property", msi_s(cb), msi_s("1")); err != .None {
				return err
			}
		}
		bytes: u64 = 0
		count: u64 = 0
		for it in items {
			if it.feature == f.id {
				bytes += u64(len(it.data))
				count += 1
			}
		}
		up := ascii_upper_id(f.id)
		if err := add_row(t, "Property", msi_s(fmt.tprintf("PART_%s_SIZE", up)), msi_s(fmt.tprintf("%d", bytes))); err != .None {
			return err
		}
		if err := add_row(t, "Property", msi_s(fmt.tprintf("PART_%s_FILES", up)), msi_s(fmt.tprintf("%d", count))); err != .None {
			return err
		}
	}
	return .None
}

@(require_results)
populate_folders_and_files :: proc(t: []Msi_Table, info: pack.App_Info, opts: Windows_Options, items: []Prepared_File) -> pack.Error {
	folder_short := eff_folder_short(info, opts)
	cab_name := eff_cabinet_name(info, opts)

	_ = add_row(t, "Directory", msi_s("TARGETDIR"), msi_null(), msi_s("SourceDir"))
	_ = add_row(t, "Directory", msi_s("ProgramFiles64Folder"), msi_s("TARGETDIR"), msi_s("."))
	_ = add_row(t, "Directory", msi_s("ProgramMenuFolder"), msi_s("TARGETDIR"), msi_s("."))
	_ = add_row(t, "Directory", msi_s("DesktopFolder"), msi_s("TARGETDIR"), msi_s("."))
	_ = add_row(t, "Directory", msi_s("AppDir"), msi_s("ProgramFiles64Folder"), msi_s(fmt.tprintf("%s|%s", folder_short, info.name)))

	dirs := make(map[string]string, 16, context.temp_allocator)
	dirs[""] = "AppDir"
	short_names := make(map[string]^map[string]bool, 16, context.temp_allocator)

	used_set :: proc(m: ^map[string]^map[string]bool, key: string) -> ^map[string]bool {
		if set, ok := m^[key]; ok {
			return set
		}
		s := new(map[string]bool, context.temp_allocator)
		s^ = make(map[string]bool, 8, context.temp_allocator)
		m^[key] = s
		return s
	}

	for it in items {
		parts := strings.split(it.rel, "/", context.temp_allocator)
		parent := ""
		for pi in 0 ..< len(parts) - 1 {
			part := parts[pi]
			path := part if len(parent) == 0 else fmt.tprintf("%s/%s", parent, part)
			if path not_in dirs {
				key := msi_identifier("D", len(dirs), path)
				sname := msi_short_name(part, used_set(&short_names, parent))
				if err := add_row(t, "Directory", msi_s(key), msi_s(dirs[parent]), msi_s(sname)); err != .None {
					return err
				}
				dirs[path] = key
			}
			parent = path
		}
	}

	for it, idx in items {
		dir := ""
		name := it.rel
		if slash := strings.last_index_byte(it.rel, '/'); slash >= 0 {
			dir = it.rel[:slash]
			name = it.rel[slash + 1:]
		}
		comp := fmt.tprintf("C_%s", it.key)
		guid := msi_guid(opts.upgrade_code, fmt.tprintf("component %s", it.rel))
		_ = add_row(t, "Component", msi_s(comp), msi_s(guid), msi_s(dirs[dir]), msi_i(ATTR_WIN64), msi_null(), msi_s(it.key))
		_ = add_row(t, "FeatureComponents", msi_s(it.feature), msi_s(comp))
		sname := msi_short_name(name, used_set(&short_names, dir))
		ver_val := msi_s(it.version) if len(it.version) > 0 else msi_null()
		lang_val := msi_s("0") if len(it.version) > 0 else msi_null()
		if err := add_row(t, "File", msi_s(it.key), msi_s(comp), msi_s(sname), msi_i(i32(len(it.data))), ver_val, lang_val, msi_i(0), msi_i(i32(idx + 1))); err != .None {
			return err
		}
	}
	return add_row(t, "Media", msi_i(1), msi_i(i32(len(items))), msi_null(), msi_s(fmt.tprintf("#%s", cab_name)), msi_null(), msi_null())
}

@(require_results)
populate_features :: proc(t: []Msi_Table, opts: Windows_Options) -> pack.Error {
	feats := effective_features(opts)
	for f, idx in feats {
		disp := i32((idx + 1) * 2)
		if err := add_row(t, "Feature", msi_s(f.id), msi_null(), msi_s(f.title), msi_s(f.description), msi_i(disp), msi_i(1), msi_s("AppDir"), msi_i(8)); err != .None {
			return err
		}
	}
	return .None
}

@(require_results)
populate_registry :: proc(t: []Msi_Table, opts: Windows_Options, items: []Prepared_File) -> pack.Error {
	if opts.test_mode {
		return .None
	}
	for r, idx in opts.registry_entries {
		comp := ""
		val := r.value
		if r.value_is_file_ref {
			fkey, ok := file_key_for_rel(items, r.target_file_rel)
			if !ok {
				return .Bad_Input
			}
			comp = fmt.tprintf("C_%s", fkey)
			val = fmt.tprintf("[#%s]", fkey)
		} else if len(r.target_file_rel) > 0 {
			fkey, ok := file_key_for_rel(items, r.target_file_rel)
			if !ok {
				return .Bad_Input
			}
			comp = fmt.tprintf("C_%s", fkey)
		} else {
			return .Bad_Input
		}
		reg_id := fmt.tprintf("RegCustom%d", idx)
		name_val := msi_s(r.name) if len(r.name) > 0 else msi_null()
		if err := add_row(t, "Registry", msi_s(reg_id), msi_i(r.root), msi_s(r.key), name_val, msi_s(val), msi_s(comp)); err != .None {
			return err
		}
	}
	return .None
}

@(require_results)
populate_path_env :: proc(t: []Msi_Table, info: pack.App_Info, opts: Windows_Options) -> pack.Error {
	if len(opts.path_feature) == 0 {
		return .None
	}
	own_key := eff_own_reg_key(info, opts)
	entries := [2][3]string{
		{"CliPathUser", "NOT (ALLUSERS = 1)", "=-PATH"},
		{"CliPathMachine", "ALLUSERS = 1", "=-*PATH"},
	}
	for e in entries {
		comp := e[0]
		cond := e[1]
		env_name := e[2]
		reg := fmt.tprintf("Reg%s", comp)
		guid := msi_guid(opts.upgrade_code, fmt.tprintf("component %s", comp))
		_ = add_row(t, "Component", msi_s(comp), msi_s(guid), msi_s("AppDir"), msi_i(ATTR_WIN64 | ATTR_REG_KEY_PATH), msi_s(cond), msi_s(reg))
		_ = add_row(t, "FeatureComponents", msi_s(opts.path_feature), msi_s(comp))
		_ = add_row(t, "Registry", msi_s(reg), msi_i(-1), msi_s(own_key), msi_s(comp), msi_s("#1"), msi_s(comp))
		if err := add_row(t, "Environment", msi_s(fmt.tprintf("Env%s", comp)), msi_s(env_name), msi_s("[~];[AppDir]"), msi_s(comp)); err != .None {
			return err
		}
	}
	return .None
}

@(require_results)
populate_shortcuts :: proc(t: []Msi_Table, info: pack.App_Info, opts: Windows_Options, items: []Prepared_File) -> pack.Error {
	app_rel := eff_app_exe_rel(opts, items)
	app_key, ok := file_key_for_rel(items, app_rel)
	if !ok {
		return .Bad_Input
	}
	app_feat := eff_primary_feature(opts)
	own_key := eff_own_reg_key(info, opts)
	folder_short := eff_folder_short(info, opts)
	desc := opts.shortcut_description if len(opts.shortcut_description) > 0 else (info.summary if len(info.summary) > 0 else info.name)

	State_Holder := "AppExeReg"
	if opts.create_shortcuts {
		Sc_Row :: struct {
			comp: string,
			dir:  string,
			cond: string,
			reg:  string,
			id:   string,
		}
		rows := [2]Sc_Row{
			{"StartMenuShortcut", "ProgramMenuFolder", "", "RegStartMenu", "StartMenuApp"},
			{"DesktopShortcut", "DesktopFolder", "DESKTOPSHORTCUT = \"1\"", "RegDesktop", "DesktopApp"},
		}
		State_Holder = "StartMenuShortcut"
		for r in rows {
			guid := msi_guid(opts.upgrade_code, fmt.tprintf("component %s", r.comp))
			cond_v := msi_s(r.cond) if len(r.cond) > 0 else msi_null()
			_ = add_row(t, "Component", msi_s(r.comp), msi_s(guid), msi_s(r.dir), msi_i(ATTR_WIN64 | ATTR_REG_KEY_PATH), cond_v, msi_s(r.reg))
			_ = add_row(t, "FeatureComponents", msi_s(app_feat), msi_s(r.comp))
			_ = add_row(t, "Registry", msi_s(r.reg), msi_i(-1), msi_s(own_key), msi_s(r.comp), msi_s("#1"), msi_s(r.comp))
			_ = add_row(
				t,
				"Shortcut",
				msi_s(r.id),
				msi_s(r.dir),
				msi_s(fmt.tprintf("%s|%s", folder_short, info.name)),
				msi_s(r.comp),
				msi_s(fmt.tprintf("[#%s]", app_key)),
				msi_null(),
				msi_s(desc),
				msi_null(),
				msi_null(),
				msi_null(),
				msi_null(),
				msi_s("AppDir"),
				msi_null(),
				msi_null(),
				msi_null(),
				msi_null(),
			)
		}
	} else {
		guid := msi_guid(opts.upgrade_code, fmt.tprintf("component %s", State_Holder))
		_ = add_row(t, "Component", msi_s(State_Holder), msi_s(guid), msi_s("AppDir"), msi_i(ATTR_WIN64 | ATTR_REG_KEY_PATH), msi_null(), msi_s("RegAppExe"))
		_ = add_row(t, "FeatureComponents", msi_s(app_feat), msi_s(State_Holder))
	}

	_ = add_row(t, "Registry", msi_s("RegAppExe"), msi_i(-1), msi_s(own_key), msi_s("AppExe"), msi_s(fmt.tprintf("[#%s]", app_key)), msi_s(State_Holder))
	_ = add_row(t, "Registry", msi_s("RegVersion"), msi_i(-1), msi_s(own_key), msi_s("Version"), msi_s("[FDMVERSION]"), msi_s(State_Holder))

	Loc_Row :: struct {
		sig:  string,
		root: i32,
		bits: i32,
	}
	for lr in ([2]Loc_Row{{"AppExeUser", 1, 0}, {"AppExeMachine", 2, 16}}) {
		_ = add_row(t, "AppSearch", msi_s("OLDAPPEXE"), msi_s(lr.sig))
		if err := add_row(t, "RegLocator", msi_s(lr.sig), msi_i(lr.root), msi_s(own_key), msi_s("AppExe"), msi_i(2 | lr.bits)); err != .None {
			return err
		}
	}
	return .None
}

@(require_results)
populate_binaries :: proc(t: []Msi_Table, info: pack.App_Info, opts: Windows_Options) -> pack.Error {
	if len(info.icon_ico) > 0 {
		_ = add_row(t, "Icon", msi_s("app.ico"), msi_bin(info.icon_ico))
		_ = add_row(t, "Binary", msi_s("AppLogo"), msi_bin(info.icon_ico))
	}
	_ = add_row(t, "Binary", msi_s("AppWhite"), msi_bin(msi_white_bitmap()))
	if len(opts.embedded_ui_dll) > 0 {
		fname := opts.embedded_ui_filename if len(opts.embedded_ui_filename) > 0 else fmt.tprintf("%s-setup.dll", info.id)
		msgs := opts.embedded_ui_messages if opts.embedded_ui_messages != 0 else REG_EMBEDDED_UI_DEFAULT
		if err := add_row(t, "MsiEmbeddedUI", msi_s("CustomSetupUI"), msi_s(fname), msi_i(1), msi_i(msgs), msi_bin(opts.embedded_ui_dll)); err != .None {
			return err
		}
	}
	return .None
}

@(require_results)
populate_upgrades :: proc(t: []Msi_Table, info: pack.App_Info, opts: Windows_Options) -> pack.Error {
	_ = add_row(t, "Upgrade", msi_s(opts.upgrade_code), msi_s("0.0.0"), msi_s(info.version), msi_null(), msi_i(0x301), msi_null(), msi_s("OLDERFOUND"))
	_ = add_row(t, "Upgrade", msi_s(opts.upgrade_code), msi_s(info.version), msi_null(), msi_null(), msi_i(2), msi_null(), msi_s("NEWERFOUND"))
	return add_row(t, "LaunchCondition", msi_s("VersionNT64"), msi_s("[ProductName] needs 64-bit Windows."))
}

@(private)
eff_own_reg_key :: proc(info: pack.App_Info, opts: Windows_Options) -> string {
	if len(opts.own_reg_key) > 0 {
		return opts.own_reg_key
	}
	return fmt.tprintf("Software\\%s\\Installer", info.name)
}

@(private)
eff_folder_short :: proc(info: pack.App_Info, opts: Windows_Options) -> string {
	if len(opts.folder_short) > 0 {
		return opts.folder_short
	}
	sq := squash_name_6(info.name)
	return fmt.tprintf("%s~1", sq)
}

@(private)
squash_name_6 :: proc(name: string) -> string {
	b: [6]u8
	n := 0
	for i in 0 ..< len(name) {
		c := name[i]
		if (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') {
			b[n] = c
			n += 1
		} else if c >= 'a' && c <= 'z' {
			b[n] = c - 32
			n += 1
		}
		if n == 6 {
			break
		}
	}
	if n == 0 {
		return "APP"
	}
	s, _ := strings.clone(string(b[:n]), context.temp_allocator)
	return s
}

@(private)
eff_cabinet_name :: proc(info: pack.App_Info, opts: Windows_Options) -> string {
	if len(opts.cabinet_name) > 0 {
		return opts.cabinet_name
	}
	return fmt.tprintf("%s.cab", info.id)
}

@(private)
eff_app_exe_rel :: proc(opts: Windows_Options, items: []Prepared_File) -> string {
	if len(opts.app_exe_rel) > 0 {
		return opts.app_exe_rel
	}
	if len(items) > 0 {
		return items[0].rel
	}
	return ""
}

@(private)
eff_features_buf: [1]Feature_Spec = {
	{id = "App", title = "Application", description = "Main application files.", checkbox_prop = "INSTALLAPP", default_on = true},
}

@(private)
effective_features :: proc(opts: Windows_Options) -> []Feature_Spec {
	if len(opts.features) > 0 {
		return opts.features
	}
	return eff_features_buf[:]
}

@(private)
eff_primary_feature :: proc(opts: Windows_Options) -> string {
	feats := effective_features(opts)
	return feats[0].id
}

@(private)
eff_feature_prop :: proc(f: Feature_Spec) -> string {
	if len(f.checkbox_prop) > 0 {
		return f.checkbox_prop
	}
	return fmt.tprintf("INSTALL%s", ascii_upper_id(f.id))
}

@(private)
ascii_upper_id :: proc(s: string) -> string {
	b := make([]u8, len(s), context.temp_allocator)
	for i in 0 ..< len(s) {
		c := s[i]
		b[i] = c - 32 if (c >= 'a' && c <= 'z') else c
	}
	return string(b)
}
