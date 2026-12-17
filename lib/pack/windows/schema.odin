// Standard Windows Installer (MSI) table schema definitions.
package pack_windows

import pack "onaz:pack/core"

// build_schema creates all 29 MSI tables in standard column order.
@(require_results)
build_schema :: proc(allocator := context.temp_allocator) -> []Msi_Table {
	t := make([dynamic]Msi_Table, 0, 30, allocator)
	append(&t, msi_table_make("Property", 1, {{"Property", "s72"}, {"Value", "l0"}}))
	append(&t, msi_table_make("Directory", 1, {{"Directory", "s72"}, {"Directory_Parent", "S72"}, {"DefaultDir", "l255"}}))
	append(&t, msi_table_make("Component", 1, {
		{"Component", "s72"}, {"ComponentId", "S38"}, {"Directory_", "s72"},
		{"Attributes", "i2"}, {"Condition", "S255"}, {"KeyPath", "S72"},
	}))
	append(&t, msi_table_make("Feature", 1, {
		{"Feature", "s38"}, {"Feature_Parent", "S38"}, {"Title", "L64"}, {"Description", "L255"},
		{"Display", "I2"}, {"Level", "i2"}, {"Directory_", "S72"}, {"Attributes", "i2"},
	}))
	append(&t, msi_table_make("FeatureComponents", 2, {{"Feature_", "s38"}, {"Component_", "s72"}}))
	append(&t, msi_table_make("File", 1, {
		{"File", "s72"}, {"Component_", "s72"}, {"FileName", "l255"}, {"FileSize", "i4"},
		{"Version", "S72"}, {"Language", "S20"}, {"Attributes", "I2"}, {"Sequence", "i4"},
	}))
	append(&t, msi_table_make("Media", 1, {
		{"DiskId", "i2"}, {"LastSequence", "i4"}, {"DiskPrompt", "L64"},
		{"Cabinet", "S255"}, {"VolumeLabel", "S32"}, {"Source", "S72"},
	}))
	append(&t, msi_table_make("Registry", 1, {
		{"Registry", "s72"}, {"Root", "i2"}, {"Key", "l255"},
		{"Name", "L255"}, {"Value", "L0"}, {"Component_", "s72"},
	}))
	append(&t, msi_table_make("Shortcut", 1, {
		{"Shortcut", "s72"}, {"Directory_", "s72"}, {"Name", "l128"}, {"Component_", "s72"},
		{"Target", "s72"}, {"Arguments", "S255"}, {"Description", "L255"}, {"Hotkey", "I2"},
		{"Icon_", "S72"}, {"IconIndex", "I2"}, {"ShowCmd", "I2"}, {"WkDir", "S72"},
		{"DisplayResourceDLL", "S255"}, {"DisplayResourceId", "I2"},
		{"DescriptionResourceDLL", "S255"}, {"DescriptionResourceId", "I2"},
	}))
	append(&t, msi_table_make("Icon", 1, {{"Name", "s72"}, {"Data", "v0"}}))
	append(&t, msi_table_make("Binary", 1, {{"Name", "s72"}, {"Data", "v0"}}))
	append(&t, msi_table_make("Environment", 1, {
		{"Environment", "s72"}, {"Name", "l255"}, {"Value", "L255"}, {"Component_", "s72"},
	}))
	append(&t, msi_table_make("AppSearch", 2, {{"Property", "s72"}, {"Signature_", "s72"}}))
	append(&t, msi_table_make("Signature", 1, {
		{"Signature", "s72"}, {"FileName", "s255"}, {"MinVersion", "S20"}, {"MaxVersion", "S20"},
		{"MinSize", "I4"}, {"MaxSize", "I4"}, {"MinDate", "I4"}, {"MaxDate", "I4"}, {"Languages", "S255"},
	}, true))
	append(&t, msi_table_make("RegLocator", 1, {
		{"Signature_", "s72"}, {"Root", "i2"}, {"Key", "s255"}, {"Name", "S255"}, {"Type", "I2"},
	}))
	append(&t, msi_table_make("MsiEmbeddedUI", 1, {
		{"MsiEmbeddedUI", "s72"}, {"FileName", "l72"}, {"Attributes", "i2"},
		{"MessageFilter", "I4"}, {"Data", "v0"},
	}))
	append(&t, msi_table_make("Upgrade", 5, {
		{"UpgradeCode", "s38"}, {"VersionMin", "S20"}, {"VersionMax", "S20"}, {"Language", "S255"},
		{"Attributes", "i4"}, {"Remove", "S255"}, {"ActionProperty", "s72"},
	}))
	append(&t, msi_table_make("LaunchCondition", 1, {{"Condition", "s255"}, {"Description", "l255"}}))
	append(&t, msi_table_make("CustomAction", 1, {
		{"Action", "s72"}, {"Type", "i2"}, {"Source", "S72"}, {"Target", "S0"}, {"ExtendedType", "I4"},
	}))
	append(&t, msi_table_make("InstallExecuteSequence", 1, {{"Action", "s72"}, {"Condition", "S255"}, {"Sequence", "I2"}}))
	append(&t, msi_table_make("InstallUISequence", 1, {{"Action", "s72"}, {"Condition", "S255"}, {"Sequence", "I2"}}))
	append(&t, msi_table_make("ActionText", 1, {{"Action", "s72"}, {"Description", "L0"}, {"Template", "L0"}}))
	append(&t, msi_table_make("TextStyle", 1, {
		{"TextStyle", "s72"}, {"FaceName", "s32"}, {"Size", "i2"}, {"Color", "I4"}, {"StyleBits", "I2"},
	}))
	append(&t, msi_table_make("Dialog", 1, {
		{"Dialog", "s72"}, {"HCentering", "i2"}, {"VCentering", "i2"}, {"Width", "i2"}, {"Height", "i2"},
		{"Attributes", "I4"}, {"Title", "L128"}, {"Control_First", "s50"}, {"Control_Default", "S50"}, {"Control_Cancel", "S50"},
	}))
	append(&t, msi_table_make("Control", 2, {
		{"Dialog_", "s72"}, {"Control", "s50"}, {"Type", "s20"}, {"X", "i2"}, {"Y", "i2"},
		{"Width", "i2"}, {"Height", "i2"}, {"Attributes", "I4"}, {"Property", "S72"},
		{"Text", "L0"}, {"Control_Next", "S50"}, {"Help", "L50"},
	}))
	append(&t, msi_table_make("ControlEvent", 5, {
		{"Dialog_", "s72"}, {"Control_", "s50"}, {"Event", "s50"},
		{"Argument", "s255"}, {"Condition", "S255"}, {"Ordering", "I2"},
	}))
	append(&t, msi_table_make("ControlCondition", 4, {
		{"Dialog_", "s72"}, {"Control_", "s50"}, {"Action", "s50"}, {"Condition", "s255"},
	}))
	append(&t, msi_table_make("EventMapping", 3, {
		{"Dialog_", "s72"}, {"Control_", "s50"}, {"Event", "s50"}, {"Attribute", "s50"},
	}))
	append(&t, msi_table_make("RadioButton", 2, {
		{"Property", "s72"}, {"Order", "i2"}, {"Value", "s64"}, {"X", "i2"}, {"Y", "i2"},
		{"Width", "i2"}, {"Height", "i2"}, {"Text", "L0"}, {"Help", "L50"},
	}))
	append(&t, msi_table_make("CheckBox", 1, {{"Property", "s72"}, {"Value", "S64"}}))
	return t[:]
}

@(require_results)
find_table :: proc(tables: []Msi_Table, name: string) -> ^Msi_Table {
	for i in 0 ..< len(tables) {
		if tables[i].name == name {
			return &tables[i]
		}
	}
	return nil
}

@(require_results)
add_row :: proc(tables: []Msi_Table, table_name: string, vals: ..Msi_Value) -> pack.Error {
	tbl := find_table(tables, table_name)
	if tbl == nil {
		return .Bad_Input
	}
	return msi_table_add_row(tbl, vals)
}

@(require_results)
file_key_for_rel :: proc(items: []Prepared_File, rel: string) -> (string, bool) {
	for it in items {
		if it.rel == rel {
			return it.key, true
		}
	}
	return "", false
}
