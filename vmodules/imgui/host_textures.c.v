module imgui

import stbi

// Textures for the GLFW + OpenGL 3 host: OpenGL textures made from RGBA pixels or
// image files (PNG, JPEG, BMP, TGA, GIF, ... through vlib's stbi), shown with image(),
// image_button() or a draw list's add_image():
//
//	mut tex := app.load_texture('logo.png')!
//	imgui.image(tex.ref(), imgui.vec2(tex.width, tex.height))
//	...
//	app.destroy_texture(mut tex)
//
// The functions need the app's OpenGL context, so call them on the thread that runs
// the app (e.g. inside the frame function), after App.new() and before shutdown().

fn C.glGenTextures(n i32, textures &u32)
fn C.glDeleteTextures(n i32, textures &u32)
fn C.glBindTexture(target u32, texture u32)
fn C.glTexParameteri(target u32, pname u32, param i32)
fn C.glPixelStorei(pname u32, param i32)
fn C.glTexImage2D(target u32, level i32, internalformat i32, width i32, height i32, border i32, format u32, typ u32, pixels voidptr)
fn C.glTexSubImage2D(target u32, level i32, xoffset i32, yoffset i32, width i32, height i32, format u32, typ u32, pixels voidptr)
fn C.glGetIntegerv(pname u32, data &i32)

const gl_texture_2d = u32(0x0DE1)
const gl_texture_binding_2d = u32(0x8069)
const gl_texture_mag_filter = u32(0x2800)
const gl_texture_min_filter = u32(0x2801)
const gl_texture_wrap_s = u32(0x2802)
const gl_texture_wrap_t = u32(0x2803)
const gl_nearest = i32(0x2600)
const gl_linear = i32(0x2601)
const gl_clamp_to_edge = i32(0x812F)
const gl_unpack_row_length = u32(0x0CF2)
const gl_unpack_alignment = u32(0x0CF5)
const gl_rgba = u32(0x1908)
const gl_unsigned_byte = u32(0x1401)

// Texture is an OpenGL texture created by the host.
pub struct Texture {
pub:
	id     u32 // the OpenGL texture name
	width  int // in pixels
	height int
}

// ref returns the TextureRef for image() and add_image().
pub fn (t Texture) ref() TextureRef {
	return TextureRef{
		id: u64(t.id)
	}
}

// size returns the texture's size in pixels as a Vec2.
pub fn (t Texture) size() Vec2 {
	return Vec2{f32(t.width), f32(t.height)}
}

// TextureFilter is how a texture is sampled when it is scaled.
pub enum TextureFilter {
	linear  // smooth
	nearest // blocky (pixel art)
}

// TextureCfg holds the options of create_texture(), load_texture() and
// load_texture_from_memory().
@[params]
pub struct TextureCfg {
pub:
	filter TextureFilter
}

fn check_rgba(len int, width int, height int) ! {
	if width <= 0 || height <= 0 {
		return error('texture size ${width}x${height} is not positive')
	}
	if i64(len) != i64(width) * i64(height) * 4 {
		return error('${len} bytes of pixels for a ${width}x${height} RGBA texture (needs ${i64(width) * height * 4})')
	}
}

fn (app &App) check_gl() ! {
	if app.window == unsafe { nil } || !app.gl_ready {
		return error('the app has no OpenGL context (shut down?)')
	}
}

// create_texture uploads `pixels` (`width` x `height` RGBA, 8 bits per channel, rows
// top to bottom, 4 * width * height bytes) into a new OpenGL texture. Free it with
// destroy_texture().
pub fn (app &App) create_texture(pixels []u8, width int, height int, cfg TextureCfg) !Texture {
	check_rgba(pixels.len, width, height)!
	app.check_gl()!
	mut last := i32(0)
	C.glGetIntegerv(gl_texture_binding_2d, &last)
	mut id := u32(0)
	C.glGenTextures(1, &id)
	if id == 0 {
		return error('glGenTextures failed')
	}
	filter := if cfg.filter == .nearest { gl_nearest } else { gl_linear }
	C.glBindTexture(gl_texture_2d, id)
	C.glTexParameteri(gl_texture_2d, gl_texture_min_filter, filter)
	C.glTexParameteri(gl_texture_2d, gl_texture_mag_filter, filter)
	C.glTexParameteri(gl_texture_2d, gl_texture_wrap_s, gl_clamp_to_edge)
	C.glTexParameteri(gl_texture_2d, gl_texture_wrap_t, gl_clamp_to_edge)
	C.glPixelStorei(gl_unpack_row_length, 0)
	C.glPixelStorei(gl_unpack_alignment, 4)
	C.glTexImage2D(gl_texture_2d, 0, i32(gl_rgba), i32(width), i32(height), 0, gl_rgba,
		gl_unsigned_byte, pixels.data)
	C.glBindTexture(gl_texture_2d, u32(last))
	return Texture{
		id:     id
		width:  width
		height: height
	}
}

// update_texture replaces all pixels of `tex` (same size and layout as for
// create_texture), e.g. for video or a canvas.
pub fn (app &App) update_texture(tex Texture, pixels []u8) ! {
	check_rgba(pixels.len, tex.width, tex.height)!
	app.check_gl()!
	mut last := i32(0)
	C.glGetIntegerv(gl_texture_binding_2d, &last)
	C.glBindTexture(gl_texture_2d, tex.id)
	C.glPixelStorei(gl_unpack_row_length, 0)
	C.glPixelStorei(gl_unpack_alignment, 4)
	C.glTexSubImage2D(gl_texture_2d, 0, 0, 0, i32(tex.width), i32(tex.height), gl_rgba,
		gl_unsigned_byte, pixels.data)
	C.glBindTexture(gl_texture_2d, u32(last))
}

// destroy_texture deletes the OpenGL texture and zeroes `tex` (id 0, size 0x0), so
// calling it again with the same variable does nothing. Do not draw it afterwards;
// commands of the current frame that use it must have been rendered. Copies of the
// Texture value made before keep the old id: OpenGL reuses texture names, so destroying
// such a copy later can delete an unrelated texture created since. Destroy each texture
// once, through one variable.
pub fn (app &App) destroy_texture(mut tex Texture) {
	if tex.id == 0 {
		return
	}
	app.check_gl() or { return }
	id := tex.id
	C.glDeleteTextures(1, &id)
	tex = Texture{}
}

// load_texture reads an image file (any format stb_image reads: PNG, JPEG, BMP, TGA,
// GIF, PSD, HDR, PNM) and uploads it as an RGBA texture.
pub fn (app &App) load_texture(path string, cfg TextureCfg) !Texture {
	img := stbi.load(path, desired_channels: 4)!
	defer {
		img.free()
	}
	return app.create_texture(unsafe { img.data.vbytes(img.width * img.height * 4) }, img.width,
		img.height, cfg)
}

// load_texture_from_memory decodes an image file's contents (see load_texture) and
// uploads it as an RGBA texture.
pub fn (app &App) load_texture_from_memory(data []u8, cfg TextureCfg) !Texture {
	if data.len == 0 {
		return error('no image data')
	}
	img := stbi.load_from_memory(data.data, data.len, desired_channels: 4)!
	defer {
		img.free()
	}
	return app.create_texture(unsafe { img.data.vbytes(img.width * img.height * 4) }, img.width,
		img.height, cfg)
}
