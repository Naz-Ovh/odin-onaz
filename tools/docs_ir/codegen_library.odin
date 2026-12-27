// Embedded Odin code generation for key libraries and landing pages.
package docs_ir

import "core:fmt"
import "core:strings"

@(private)
emit_landing_numbers :: proc(g: ^Codegen, numbers: []Library_Landing_Number) -> string {
	if len(numbers) == 0 {
		return "nil"
	}
	exprs := make([dynamic]string, 0, len(numbers), g.scratch_alloc)
	for number in numbers {
		b: strings.Builder
		strings.builder_init(&b, g.scratch_alloc)
		strings.write_string(&b, "docs_ir.Library_Landing_Number{label = ")
		write_odin_string(&b, number.label)
		strings.write_string(&b, ", value = ")
		write_odin_string(&b, number.value)
		strings.write_string(&b, ", note = ")
		write_odin_string(&b, number.note)
		strings.write_byte(&b, '}')
		append(&exprs, strings.to_string(b))
	}
	return slice_of_exprs(g, "docs_ir.Library_Landing_Number", exprs[:])
}

@(private)
emit_landing_expr :: proc(g: ^Codegen, landing: ^Library_Landing) -> string {
	b: strings.Builder
	strings.builder_init(&b, g.scratch_alloc)
	strings.write_string(&b, "docs_ir.Library_Landing{headline = ")
	write_odin_string(&b, landing.headline)
	strings.write_string(&b, ", text = ")
	write_odin_string(&b, landing.text)
	strings.write_string(&b, ", code = ")
	write_odin_string(&b, landing.code)
	strings.write_string(&b, ", drawing = ")
	write_odin_string(&b, landing.drawing)
	if len(landing.numbers) > 0 {
		numbers := emit_landing_numbers(g, landing.numbers)
		fmt.sbprintf(&b, ", numbers = %s", numbers)
	}
	if len(landing.does) > 0 {
		does := emit_string_slice(g, landing.does)
		fmt.sbprintf(&b, ", does = %s", does)
	}
	if len(landing.does_not) > 0 {
		does_not := emit_string_slice(g, landing.does_not)
		fmt.sbprintf(&b, ", does_not = %s", does_not)
	}
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}

@(private)
emit_library_sections :: proc(g: ^Codegen, lib: ^Library) -> string {
	if len(lib.sections) == 0 {
		return "nil"
	}
	exprs := make([dynamic]string, 0, len(lib.sections), g.scratch_alloc)
	for si in 0 ..< len(lib.sections) {
		append(&exprs, emit_section(g, &lib.sections[si]))
	}
	return slice_of_exprs(g, "docs_ir.Section", exprs[:])
}

// emit_library renders one Library value for the embedded catalog.
@(private)
emit_library :: proc(g: ^Codegen, lib: ^Library) -> string {
	packages := emit_string_slice(g, lib.packages)
	landing := emit_landing_expr(g, &lib.landing)
	sections := emit_library_sections(g, lib)
	b: strings.Builder
	strings.builder_init(&b, g.scratch_alloc)
	strings.write_string(&b, "docs_ir.Library{id = ")
	write_odin_string(&b, lib.id)
	strings.write_string(&b, ", name = ")
	write_odin_string(&b, lib.name)
	strings.write_string(&b, ", tagline = ")
	write_odin_string(&b, lib.tagline)
	strings.write_string(&b, ", accent = ")
	write_odin_string(&b, lib.accent)
	if len(lib.packages) > 0 {
		fmt.sbprintf(&b, ", packages = %s", packages)
	}
	if len(lib.site_packages) > 0 {
		exprs := make([dynamic]string, 0, len(lib.site_packages), g.scratch_alloc)
		for pi in 0 ..< len(lib.site_packages) {
			append(&exprs, emit_package_spec(g, &lib.site_packages[pi]))
		}
		site_packages := slice_of_exprs(g, "docs_ir.Package_Spec", exprs[:])
		fmt.sbprintf(&b, ", site_packages = %s", site_packages)
	}
	fmt.sbprintf(&b, ", landing = %s", landing)
	if len(lib.sections) > 0 {
		fmt.sbprintf(&b, ", sections = %s", sections)
	}
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}
