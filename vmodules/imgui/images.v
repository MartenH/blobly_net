module imgui

// Images and textures. A texture is identified by a TextureRef: the renderer's
// texture id (ImTextureID; for the GLFW + OpenGL 3 host, an OpenGL texture name, see
// App.create_texture) or a texture Dear ImGui manages itself (ImTextureData, e.g. the
// font atlas).

// TextureRef is Dear ImGui's ImTextureRef: either a renderer texture id or an
// ImTextureData, never both. Create it as a literal, `imgui.TextureRef{id: tex_id}`,
// with texture_ref(), or from a host texture (Texture.ref()).
pub struct TextureRef {
pub mut:
	tex_data &C.ImTextureData = unsafe { nil } // a texture managed by Dear ImGui
	id       u64 // a renderer texture id (ImTextureRef::_TexID)
}

// texture_ref returns a TextureRef for the renderer texture id `id`.
pub fn texture_ref(id u64) TextureRef {
	return TextureRef{
		id: id
	}
}

// c converts to cimgui's ImTextureRef.
pub fn (t TextureRef) c() C.ImTextureRef_c {
	return C.ImTextureRef_c{
		_TexData: t.tex_data
		_TexID:   t.id
	}
}

// from_c converts an ImTextureRef.
pub fn TextureRef.from_c(t C.ImTextureRef_c) TextureRef {
	return TextureRef{
		tex_data: t._TexData
		id:       t._TexID
	}
}

// tex_id returns the renderer texture id: the ImTextureData's id when the reference is
// to one (0 until the renderer has created it), else `id` (ImTextureRef::GetTexID).
pub fn (t TextureRef) tex_id() u64 {
	r := t.c()
	return C.ImTextureRef_GetTexID(&r)
}

// ---- image widgets

// ImageCfg holds the options of image().
@[params]
pub struct ImageCfg {
pub:
	uv0 Vec2 // texture coordinates of the top-left corner
	uv1 Vec2 = Vec2{1, 1} // texture coordinates of the bottom-right corner
}

// image shows texture `tex` at `image_size` pixels, padded by style.ImageBorderSize.
pub fn image(tex TextureRef, image_size Vec2, cfg ImageCfg) {
	C.igImage(tex.c(), image_size.c(), cfg.uv0.c(), cfg.uv1.c())
}

// ImageWithBgCfg holds the options of image_with_bg().
@[params]
pub struct ImageWithBgCfg {
pub:
	uv0      Vec2 // texture coordinates of the top-left corner
	uv1      Vec2 = Vec2{1, 1} // texture coordinates of the bottom-right corner
	bg_col   Vec4 // background colour drawn under the image
	tint_col Vec4 = Vec4{1, 1, 1, 1} // multiplied with the texture
}

// image_with_bg shows texture `tex` at `image_size` pixels over a background colour,
// tinted.
pub fn image_with_bg(tex TextureRef, image_size Vec2, cfg ImageWithBgCfg) {
	C.igImageWithBg(tex.c(), image_size.c(), cfg.uv0.c(), cfg.uv1.c(), cfg.bg_col.c(),
		cfg.tint_col.c())
}

// ImageButtonCfg holds the options of image_button().
@[params]
pub struct ImageButtonCfg {
pub:
	uv0      Vec2 // texture coordinates of the top-left corner
	uv1      Vec2 = Vec2{1, 1} // texture coordinates of the bottom-right corner
	bg_col   Vec4 // background colour drawn under the image
	tint_col Vec4 = Vec4{1, 1, 1, 1} // multiplied with the texture
}

// image_button is a button showing texture `tex` at `image_size` pixels, padded by
// style.FramePadding; returns true when it was clicked. `str_id` is its id.
pub fn image_button(str_id string, tex TextureRef, image_size Vec2, cfg ImageButtonCfg) bool {
	return C.igImageButton(cstr(str_id), tex.c(), image_size.c(), cfg.uv0.c(), cfg.uv1.c(),
		cfg.bg_col.c(), cfg.tint_col.c())
}

// ---- ImTextureData: textures Dear ImGui manages (the font atlas), as renderer
// backends see them. Applications normally only need TextureRef.

// create allocates zeroed pixels for a `w` x `h` texture of `format` (ImTextureData::Create).
pub fn (t &C.ImTextureData) create(format TextureFormat, w int, h int) {
	C.ImTextureData_Create(t, format, i32(w), i32(h))
}

// destroy_pixels frees the CPU-side pixels.
pub fn (t &C.ImTextureData) destroy_pixels() {
	C.ImTextureData_DestroyPixels(t)
}

// pixels returns the CPU-side pixels: size_in_bytes() bytes, pitch() bytes per row.
// The texture must have pixels.
pub fn (t &C.ImTextureData) pixels() voidptr {
	return C.ImTextureData_GetPixels(t)
}

// pixels_at returns the address of pixel (`x`, `y`). The texture must have pixels.
pub fn (t &C.ImTextureData) pixels_at(x int, y int) voidptr {
	return C.ImTextureData_GetPixelsAt(t, i32(x), i32(y))
}

// size_in_bytes is width * height * bytes per pixel.
pub fn (t &C.ImTextureData) size_in_bytes() int {
	return int(C.ImTextureData_GetSizeInBytes(t))
}

// pitch is the number of bytes per row (width * bytes per pixel).
pub fn (t &C.ImTextureData) pitch() int {
	return int(C.ImTextureData_GetPitch(t))
}

// tex_ref returns a TextureRef to this texture, e.g. for image() of the font atlas.
pub fn (t &C.ImTextureData) tex_ref() TextureRef {
	return TextureRef.from_c(C.ImTextureData_GetTexRef(t))
}

// tex_id returns the renderer's id of the texture (0 until the renderer created it).
pub fn (t &C.ImTextureData) tex_id() u64 {
	return C.ImTextureData_GetTexID(t)
}

// set_tex_id stores the renderer's id of the texture. For renderer backends, after
// they created it.
pub fn (t &C.ImTextureData) set_tex_id(tex_id u64) {
	C.ImTextureData_SetTexID(t, tex_id)
}

// set_status reports the texture's state to Dear ImGui. For renderer backends, after
// they handled a request (.ok after creating or updating, .destroyed after destroying).
pub fn (t &C.ImTextureData) set_status(status TextureStatus) {
	C.ImTextureData_SetStatus(t, status)
}
