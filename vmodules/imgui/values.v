module imgui

// Helpers shared by the value widgets (widgets_drag.v, widgets_slider.v,
// widgets_input.v, widgets_value.v).
//
// The scalar widgets (drag_scalar, slider_scalar, input_scalar, ...) are generic over
// the V number type of the value: i8, u8, i16, u16, i32, u32, int, i64, u64, f32 and f64.
// data_type_of() gives the Dear ImGui data type of each.
//
// C `int` is 32 bits and V's `int` is 64 bits here, so the int widgets copy the values
// through i32 temporaries and write back only the components Dear ImGui changed: a
// value outside the i32 range is shown truncated but is not overwritten unless it is
// edited.

// data_type_of returns the Dear ImGui data type (ImGuiDataType) of the V number type T:
// i8 .s8, u8 .u8, i16 .s16, u16 .u16, i32 .s32, u32 .u32, int .s32 or .s64 (by its size),
// i64 .s64, u64 .u64, f32 .float, f64 .double. Other types do not compile.
pub fn data_type_of[T]() DataType {
	$if T is i8 {
		return .s8
	} $else $if T is u8 {
		return .u8
	} $else $if T is i16 {
		return .s16
	} $else $if T is u16 {
		return .u16
	} $else $if T is i32 {
		return .s32
	} $else $if T is u32 {
		return .u32
	} $else $if T is int {
		return if sizeof(int) == 8 { DataType.s64 } else { DataType.s32 }
	} $else $if T is i64 {
		return .s64
	} $else $if T is u64 {
		return .u64
	} $else $if T is f32 {
		return .float
	} $else $if T is f64 {
		return .double
	} $else {
		$compile_error('imgui: the scalar widgets take i8, u8, i16, u16, i32, u32, int, i64, u64, f32 or f64')
	}
}

// opt_ptr returns a pointer to `store`, set to the value of `o`, or nil for none (Dear
// ImGui's NULL for an optional bound or step).
fn opt_ptr[T](o ?T, mut store T) voidptr {
	if x := o {
		store = x
		return voidptr(&store)
	}
	return unsafe { nil }
}

// ints_in copies `n` (<= 4) V ints at `v` into C ints.
fn ints_in(v &int, n int) [4]i32 {
	mut x := [4]i32{}
	for i in 0 .. n {
		x[i] = i32(unsafe { v[i] })
	}
	return x
}

// ints_out writes back the C ints of `x` that differ from the V ints at `v`.
fn ints_out(x [4]i32, v &int, n int) {
	for i in 0 .. n {
		unsafe {
			if x[i] != i32(v[i]) {
				v[i] = int(x[i])
			}
		}
	}
}
