// vimgui_ftmodule.h - the FreeType modules of the bundled FreeType (Windows and macOS;
// native.mk compiles FreeType with FT_CONFIG_MODULES_H pointing here instead of
// FreeType's default list in include/freetype/config/ftmodule.h).
//
// The outline font formats Dear ImGui loads (TrueType, OpenType/CFF, Type 1, CID,
// Type 42, WOFF through FreeType's own zlib), the hinters and the anti-aliased and
// monochrome renderers. Left out: the X11/Windows bitmap formats (BDF, PCF, Windows
// FNT), PFR, and the SDF and OT-SVG renderers, which Dear ImGui does not use.
FT_USE_MODULE( FT_Module_Class, autofit_module_class )
FT_USE_MODULE( FT_Driver_ClassRec, tt_driver_class )
FT_USE_MODULE( FT_Driver_ClassRec, t1_driver_class )
FT_USE_MODULE( FT_Driver_ClassRec, cff_driver_class )
FT_USE_MODULE( FT_Driver_ClassRec, t1cid_driver_class )
FT_USE_MODULE( FT_Driver_ClassRec, t42_driver_class )
FT_USE_MODULE( FT_Module_Class, psaux_module_class )
FT_USE_MODULE( FT_Module_Class, psnames_module_class )
FT_USE_MODULE( FT_Module_Class, pshinter_module_class )
FT_USE_MODULE( FT_Module_Class, sfnt_module_class )
FT_USE_MODULE( FT_Renderer_Class, ft_smooth_renderer_class )
FT_USE_MODULE( FT_Renderer_Class, ft_raster1_renderer_class )
