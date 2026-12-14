// Windows Installer custom actions, execute & UI sequences, firewall
// rules, and progress ActionText entries.
package pack_windows

import "core:fmt"
import "core:strings"
import pack "onaz:pack/core"

@(require_results)
populate_custom_actions :: proc(t: []Msi_Table, opts: Windows_Options, items: []Prepared_File) -> pack.Error {
	app_rel := eff_app_exe_rel(opts, items)
	app_key, ok := file_key_for_rel(items, app_rel)
	if !ok {
		return .Bad_Input
	}
	app_exe_name := app_rel
	if slash := strings.last_index_byte(app_rel, '/'); slash >= 0 {
		app_exe_name = app_rel[slash + 1:]
	}

	Ca_Row :: struct {
		name:   string,
		kind:   i32,
		source: string,
		target: string,
	}
	rows := [?]Ca_Row{
		{"SetRootDrive", 51, "ROOTDRIVE", "[WindowsVolume]"},
		{"SetAppDir", 35, "AppDir", "[FDMDIR]"},
		{"SetArpLocation", 51, "ARPINSTALLLOCATION", "[AppDir]"},
		{"SetShownDir", 51, "ShownDir", "[AppDir]"},
		{"SetLaunchExe", 51, "LaunchExe", fmt.tprintf("[AppDir]%s", app_exe_name)},
		{"SetExplorerExe", 51, "ExplorerExe", "[WindowsFolder]explorer.exe"},
		{"LaunchAppUi", 0x32 | 0xC0, "LaunchExe", ""},
		{"PreventDowngrade", 19, "", "A newer version of [ProductName] is already installed."},
	}
	for r in rows {
		src := msi_s(r.source) if len(r.source) > 0 else msi_null()
		tgt := msi_s(r.target) if len(r.target) > 0 else msi_null()
		if err := add_row(t, "CustomAction", msi_s(r.name), msi_i(r.kind), src, tgt, msi_null()); err != .None {
			return err
		}
	}

	if len(opts.quit_args) > 0 {
		_ = add_row(t, "CustomAction", msi_s("QuitApp"), msi_i(0x32 | 0x40), msi_s("OLDAPPEXE"), msi_s(opts.quit_args), msi_null())
		_ = add_row(t, "CustomAction", msi_s("QuitAppLegacy"), msi_i(0x22 | 0x40), msi_s("AppDir"), msi_s(fmt.tprintf("\"[AppDir]%s\" %s", app_exe_name, opts.quit_args)), msi_null())
	}
	if len(opts.uninstall_cleanup_args) > 0 {
		_ = add_row(t, "CustomAction", msi_s("UninstallCleanup"), msi_i(0x12 | 0x400 | 0x40), msi_s(app_key), msi_s(opts.uninstall_cleanup_args), msi_null())
	}
	if len(opts.launch_silent_args) > 0 {
		_ = add_row(t, "CustomAction", msi_s("LaunchAppSilent"), msi_i(0x12 | 0xC0), msi_s(app_key), msi_s(opts.launch_silent_args), msi_null())
	}
	if len(opts.done_folder_rel) > 0 {
		win_rel, _ := strings.replace_all(opts.done_folder_rel, "/", "\\", context.temp_allocator)
		_ = add_row(t, "CustomAction", msi_s("OpenDoneFolder"), msi_i(0x32 | 0xC0), msi_s("ExplorerExe"), msi_s(fmt.tprintf("\"[ShownDir]%s\"", win_rel)), msi_null())
	}

	if len(opts.firewall_rule_name) > 0 {
		fw_kind := i32(0x22 | 0x40 | 0x400 | 0x800)
		del_cmd := fmt.tprintf("\"[SystemFolder]netsh.exe\" advfirewall firewall delete rule name=\"%s\" program=\"[AppDir]%s\"", opts.firewall_rule_name, app_exe_name)
		add_cmd := fmt.tprintf("\"[SystemFolder]netsh.exe\" advfirewall firewall add rule name=\"%s\" dir=in action=allow program=\"[AppDir]%s\" enable=yes profile=any", opts.firewall_rule_name, app_exe_name)
		_ = add_row(t, "CustomAction", msi_s("FirewallRemove"), msi_i(fw_kind), msi_s("TARGETDIR"), msi_s(del_cmd), msi_null())
		_ = add_row(t, "CustomAction", msi_s("FirewallReset"), msi_i(fw_kind), msi_s("TARGETDIR"), msi_s(del_cmd), msi_null())
		_ = add_row(t, "CustomAction", msi_s("FirewallAdd"), msi_i(fw_kind), msi_s("TARGETDIR"), msi_s(add_cmd), msi_null())
	}
	return .None
}

@(require_results)
populate_sequences :: proc(t: []Msi_Table, opts: Windows_Options) -> pack.Error {
	app_feat := eff_primary_feature(opts)
	real := " AND NOT FDMTEST" if opts.test_mode else ""

	Seq_Row :: struct {
		action: string,
		cond:   string,
		seq:    i32,
	}
	exec_seq := [?]Seq_Row{
		{"LaunchConditions", "", 100},
		{"FindRelatedProducts", "", 200},
		{"PreventDowngrade", "NEWERFOUND", 210},
		{"AppSearch", "", 300},
		{"ValidateProductID", "", 700},
		{"SetRootDrive", "", 790},
		{"CostInitialize", "", 800},
		{"FileCost", "", 900},
		{"CostFinalize", "", 1000},
		{"SetAppDir", "FDMDIR", 1001},
		{"SetArpLocation", "", 1005},
		{"MigrateFeatureStates", "", 1200},
		{"InstallValidate", "", 1400},
		{"InstallInitialize", "", 1500},
		{"RemoveExistingProducts", "", 1501},
		{"ProcessComponents", "", 1600},
		{"UnpublishFeatures", "", 1800},
		{"RemoveRegistryValues", "", 2600},
		{"RemoveShortcuts", "", 3200},
		{"RemoveEnvironmentStrings", "", 3300},
		{"RemoveFiles", "", 3500},
		{"RemoveFolders", "", 3600},
		{"CreateFolders", "", 3700},
		{"InstallFiles", "", 4000},
		{"CreateShortcuts", "", 4500},
		{"WriteRegistryValues", "", 5000},
		{"WriteEnvironmentStrings", "", 5200},
		{"RegisterUser", "", 6000},
		{"RegisterProduct", "", 6100},
		{"PublishFeatures", "", 6300},
		{"PublishProduct", "", 6400},
		{"InstallFinalize", "", 6600},
	}
	for r in exec_seq {
		c := msi_s(r.cond) if len(r.cond) > 0 else msi_null()
		_ = add_row(t, "InstallExecuteSequence", msi_s(r.action), c, msi_i(r.seq))
	}

	if len(opts.quit_args) > 0 {
		_ = add_row(t, "InstallExecuteSequence", msi_s("QuitApp"), msi_s(fmt.tprintf("OLDAPPEXE%s", real)), msi_i(1390))
		_ = add_row(t, "InstallExecuteSequence", msi_s("QuitAppLegacy"), msi_s(fmt.tprintf("NOT OLDAPPEXE AND OLDERFOUND%s", real)), msi_i(1391))
	}
	if len(opts.uninstall_cleanup_args) > 0 {
		cond := fmt.tprintf("!%s = 3 AND &%s = 2 AND NOT UPGRADINGPRODUCTCODE%s", app_feat, app_feat, real)
		_ = add_row(t, "InstallExecuteSequence", msi_s("UninstallCleanup"), msi_s(cond), msi_i(3450))
	}
	if len(opts.launch_silent_args) > 0 {
		cond := fmt.tprintf("LAUNCHAPP = \"1\" AND UILevel < 5 AND NOT FDMEMBEDDED AND NOT (REMOVE ~= \"ALL\") AND (&%s = 3 OR (!%s = 3 AND &%s <> 2))%s", app_feat, app_feat, app_feat, real)
		_ = add_row(t, "InstallExecuteSequence", msi_s("LaunchAppSilent"), msi_s(cond), msi_i(6700))
	}
	if len(opts.firewall_rule_name) > 0 {
		add_cond := fmt.tprintf("ALLUSERS = \"1\" AND NOT (REMOVE ~= \"ALL\") AND (&%s = 3 OR (!%s = 3 AND &%s <> 2))%s", app_feat, app_feat, app_feat, real)
		rm_cond := fmt.tprintf("ALLUSERS = \"1\" AND (REMOVE ~= \"ALL\" OR (!%s = 3 AND &%s = 2))%s", app_feat, app_feat, real)
		_ = add_row(t, "InstallExecuteSequence", msi_s("FirewallRemove"), msi_s(rm_cond), msi_i(3451))
		_ = add_row(t, "InstallExecuteSequence", msi_s("FirewallReset"), msi_s(add_cond), msi_i(4490))
		_ = add_row(t, "InstallExecuteSequence", msi_s("FirewallAdd"), msi_s(add_cond), msi_i(4491))
	}

	ui_seq := [?]Seq_Row{
		{"FatalErrorDlg", "", -3},
		{"UserExitDlg", "", -2},
		{"ExitDlg", "", -1},
		{"LaunchConditions", "", 100},
		{"FindRelatedProducts", "", 200},
		{"PreventDowngrade", "NEWERFOUND", 210},
		{"AppSearch", "", 300},
		{"SetRootDrive", "", 790},
		{"CostInitialize", "", 800},
		{"FileCost", "", 900},
		{"CostFinalize", "", 1000},
		{"SetAppDir", "FDMDIR", 1001},
		{"SetShownDir", "", 1002},
		{"SetLaunchExe", "", 1003},
		{"SetExplorerExe", "", 1004},
		{"WelcomeDlg", "NOT Installed", 1230},
		{"MaintenanceDlg", "Installed AND NOT RESUME AND NOT Preselected", 1250},
		{"ProgressDlg", "", 1280},
		{"ExecuteAction", "", 1300},
	}
	for r in ui_seq {
		c := msi_s(r.cond) if len(r.cond) > 0 else msi_null()
		if err := add_row(t, "InstallUISequence", msi_s(r.action), c, msi_i(r.seq)); err != .None {
			return err
		}
	}
	return .None
}

@(require_results)
populate_action_texts :: proc(t: []Msi_Table) -> pack.Error {
	texts := [?][2]string{
		{"LaunchConditions", "Checking this PC"},
		{"FindRelatedProducts", "Looking for an installed copy"},
		{"AppSearch", "Looking for an installed copy"},
		{"MigrateFeatureStates", "Reading the installed copy"},
		{"CostInitialize", "Computing space"},
		{"FileCost", "Computing space"},
		{"CostFinalize", "Computing space"},
		{"GenerateScript", "Preparing"},
		{"ProcessComponents", "Registering components"},
		{"UnpublishFeatures", "Unregistering the app"},
		{"RemoveShortcuts", "Removing shortcuts"},
		{"RemoveFolders", "Removing folders"},
		{"CreateFolders", "Creating folders"},
		{"PublishFeatures", "Registering the app"},
		{"RegisterUser", "Registering the app"},
		{"RollbackCleanup", "Cleaning up"},
		{"QuitApp", "Closing the running application"},
		{"QuitAppLegacy", "Closing the running application"},
		{"InstallValidate", "Checking the installation"},
		{"RemoveExistingProducts", "Removing the older version"},
		{"RemoveFiles", "Removing files"},
		{"InstallFiles", "Copying files"},
		{"FirewallRemove", "Removing firewall rule"},
		{"FirewallReset", "Updating firewall rule"},
		{"FirewallAdd", "Allowing incoming connections"},
		{"CreateShortcuts", "Creating shortcuts"},
		{"WriteRegistryValues", "Writing settings"},
		{"RemoveRegistryValues", "Removing settings"},
		{"WriteEnvironmentStrings", "Updating PATH"},
		{"RemoveEnvironmentStrings", "Updating PATH"},
		{"RegisterProduct", "Registering the app"},
		{"PublishProduct", "Registering the app"},
	}
	for pair in texts {
		if err := add_row(t, "ActionText", msi_s(pair[0]), msi_s(pair[1]), msi_null()); err != .None {
			return err
		}
	}
	return .None
}
