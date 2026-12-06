// vimgui_fonts.h - C helpers of the font wrappers (font_atlas.v).
#ifndef VIMGUI_FONTS_H
#define VIMGUI_FONTS_H

#include <string.h>
#include "vimgui.h"

// vimgui_fonts_memdup copies `size` bytes into Dear ImGui's heap (ImGui::MemAlloc), for
// data that the font atlas owns and frees with ImGui::MemFree (ImFontConfig::FontData
// with FontDataOwnedByAtlas).
static inline void* vimgui_fonts_memdup(const void* src, size_t size)
{
    void* p = igMemAlloc(size);
    if (p != NULL && size > 0)
        memcpy(p, src, size);
    return p;
}

#endif // VIMGUI_FONTS_H
