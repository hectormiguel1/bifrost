package component_hash

import "base:intrinsics"
import "base:runtime"
import "core:hash"
import "core:mem"

// For scalars and flat, padding-free structs of scalars. Never hash a
// pointer or slice descriptor as a substitute for the data it refers to.
hash_bits :: proc(model: ^$T) -> u64 {
	when intrinsics.type_is_struct(T) {
		#assert(!intrinsics.type_struct_has_implicit_padding(T), "Use a custom key for padded structs")
		info := runtime.type_info_base(type_info_of(T)).variant.(^runtime.Type_Info_Struct)
		if .raw_union in info.flags do panic("Supply an explicit key for unions")
		for field in info.types[:info.field_count] do check_scalar(field)
	} else {
		#assert(intrinsics.type_is_integer(T) || intrinsics.type_is_float(T) || intrinsics.type_is_boolean(T) ||
		        intrinsics.type_is_enum(T) || intrinsics.type_is_bit_set(T) || T == rune, "Supply an explicit key for complex state")
	}
	return hash.fnv64a(mem.byte_slice(model, size_of(T)))
}

@(private)
check_scalar :: proc(info: ^runtime.Type_Info) {
	#partial switch _ in runtime.type_info_base(info).variant {
	case ^runtime.Type_Info_Integer, ^runtime.Type_Info_Rune, ^runtime.Type_Info_Float,
	     ^runtime.Type_Info_Boolean, ^runtime.Type_Info_Enum, ^runtime.Type_Info_Bit_Set:
	case:
		panic("Expected a scalar component key. Supply an explicit revision for complex state.")
	}
}

hash_init :: proc() -> u64 {
	return 0xcbf29ce484222325
}

// Hash one scalar or the contents of an Odin string. Mix the length so
// ("a", "bc") and ("ab", "c") have distinct field boundaries.
hash_add :: proc(h: ^u64, value: any) {
	if value.data == nil do panic("Expected a scalar or string component key")
	data: []byte
	if runtime.typeid_base(value.id) == string {
		data = transmute([]byte)(cast(^string)value.data)^
	} else {
		ti := type_info_of(value.id)
		check_scalar(ti)
		data = mem.byte_slice(value.data, ti.size)
	}
	h^ = hash.fnv64a(data, mix_hash(h^ ~ u64(len(data))))
}

hash_finish :: proc(h: u64) -> u64 {
	return mix_hash(h)
}

hash_values :: proc(values: ..any) -> u64 {
	h := hash_init()
	for value in values do hash_add(&h, value)
	return hash_finish(h)
}

@(private)
mix_hash :: proc(x: u64) -> u64 {
	z := x + 0x9e3779b97f4a7c15
	z = (z ~ (z >> 30)) * 0xbf58476d1ce4e5b9
	z = (z ~ (z >> 27)) * 0x94d049bb133111eb
	return z ~ (z >> 31)
}
