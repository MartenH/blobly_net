# Third-party notices

v-imgui itself is MIT licensed (see `LICENSE`). This repository vendors no
third-party code. `make native` downloads the following into `build/` and compiles
them into `build/libvimgui.a` (Dear ImGui, cimgui) and `build/libvimplot.a` (ImPlot,
cimplot), and on Windows and macOS also `build/libglfw3.a` (GLFW) and
`build/libfreetype.a` (FreeType). The prebuilt packages of a release
(`vimgui-<version>-<platform>.tar.gz`) contain the same libraries, built from the same
sources, with these licences in their `licenses/` directory, which `make` installs as
`build/licenses/` with the package. Programs that use the module link these libraries
statically; programs that import `imgui.plot` also `libvimplot.a`.

| component | version | licence | copyright | in |
|-----------|---------|---------|-----------|----|
| [Dear ImGui](https://github.com/ocornut/imgui) | 1.92.8 docking (`b61e563`) | MIT | Omar Cornut | every platform |
| [cimgui](https://github.com/cimgui/cimgui) | `053280d` | MIT | Stephan Dilly | every platform |
| stb_truetype, stb_rect_pack, stb_textedit (inside Dear ImGui) | as shipped with Dear ImGui | MIT or public domain | Sean Barrett | every platform |
| ProggyClean font (Dear ImGui's default font, embedded in `imgui_draw.cpp`) | as shipped with Dear ImGui | MIT | Tristan Grimmer | every platform |
| ProggyForever font, minimal subset (embedded in `imgui_draw.cpp`) | as shipped with Dear ImGui | MIT | Disco Hello, Tristan Grimmer | every platform |
| Khronos OpenGL header excerpt (`glcorearb.h`, in Dear ImGui's `imgui_impl_opengl3_loader.h`) | as shipped with Dear ImGui | MIT | The Khronos Group Inc. | every platform |
| gl3w (imgl3w, the generator of Dear ImGui's OpenGL loader `imgui_impl_opengl3_loader.h`; https://github.com/dearimgui/gl3w_stripped) | as shipped with Dear ImGui | public domain (Unlicense-style dedication) | none (dedicated to the public domain by its authors) | every platform |
| Joyo and Jinmeiyo Kanji lists (the data of `GetGlyphRangesJapanese`, in `imgui_draw.cpp`) | as shipped with Dear ImGui | CC BY 4.0 | Agency for Cultural Affairs and Ministry of Justice of Japan | every platform |
| [ImPlot](https://github.com/epezent/implot) | 1.1 WIP (`1351ab2`) | MIT | Evan Pezent | every platform |
| [cimplot](https://github.com/cimgui/cimplot) | `999ce3e` | MIT | Victor Bombí | every platform |
| [GLFW](https://www.glfw.org) | 3.5.1 (`d9d6f0f`) | zlib | Marcus Geelnard, Camilla Löwy | Windows, macOS |
| [SDL_GameControllerDB](https://github.com/mdqinc/SDL_GameControllerDB) gamepad mappings (GLFW's `src/mappings.h`, compiled into `input.c`) | as shipped with GLFW | zlib | Sam Lantinga | Windows, macOS |
| [FreeType](https://freetype.org) | 2.14.3 (`0a0221a`) | FreeType License (FTL), chosen from its FTL/GPLv2 dual licence | The FreeType Project | Windows, macOS |
| zlib (FreeType's copy in `src/gzip`, for WOFF fonts) | as shipped with FreeType | zlib | Jean-loup Gailly, Mark Adler | Windows, macOS |
| FreeType's hash functions (`src/base/fthash.c`, from its former BDF driver) | as shipped with FreeType | X11/MIT style | Computing Research Labs, New Mexico State University; Francesco Zappa Nardelli | Windows, macOS |

The bundled FreeType is built with FreeType's default options and only the modules
listed in `c/vimgui_ftmodule.h` (TrueType, CFF, Type 1, CID, Type 42, the hinters and
renderers); its BDF and PCF drivers are not included. Its base module does include
`fthash.c`, which came from the BDF driver and keeps that driver's X11-style licence
(listed above; FreeType's `LICENSE.TXT` names it). Its HarfBuzz bridge is compiled out
(no HarfBuzz).

**FreeType's credit requirement.** The FreeType License requires every program that
contains FreeType to say so in its documentation. A program built with v-imgui on
Windows or macOS contains FreeType; include a credit such as the one the FTL suggests:

> Portions of this software are copyright © 2026 The FreeType Project
> (https://freetype.org). All rights reserved.

The host's image loading (`app.load_texture`, `host_textures.c.v`) uses V's `stbi`
module, which compiles [stb_image](https://github.com/nothings/stb) (MIT or public
domain, Sean Barrett) from V's own `thirdparty/` directory into programs that use it.

The generated files (`gen_*.v`, `c/vimgui_layout.cpp`, `c/vimgui_bitfields.h`,
`tests/gen_*_test.v`) are derived from cimgui's description of the Dear ImGui API, and
`plot/gen_*.v`, `c/vimplot_*` and `tests/gen_plot_*_test.v` from cimplot's description
of the ImPlot API.

On Linux, programs that use the module link these system libraries dynamically:

| component | licence |
|-----------|---------|
| [FreeType](https://freetype.org) | FreeType License (FTL) or GPLv2, at your choice |
| [GLFW](https://www.glfw.org) | zlib |
| OpenGL (Mesa or the GPU vendor's driver) | the driver's licence |

On Windows a program links the C and C++ runtime of MinGW-w64 gcc: libgcc and libstdc++
statically (GPLv3 with the GCC Runtime Library Exception, which allows this for any
program compiled by gcc), and winpthreads statically too (MSYS2's libstdc++ uses it; MIT,
with parts under a BSD licence: the mingw-w64 project, Lockless Inc.), the UCRT and the
Windows system libraries (`opengl32`, `gdi32`, ...) dynamically. These come from your
MinGW-w64 toolchain, not from v-imgui. On macOS it links the system's libc++ and
frameworks.

When you distribute a program built with v-imgui, include the MIT notices of Dear ImGui
and cimgui (`build/cimgui/imgui/LICENSE.txt`, `build/cimgui/LICENSE`; in a prebuilt
package `licenses/dear-imgui.txt`, `licenses/cimgui.txt`) and the notices of the code
and data Dear ImGui embeds: the ProggyClean and ProggyForever fonts, the Khronos header
excerpt and the CC BY 4.0 attribution of the Kanji lists ([Notice texts](#notice-texts)
below; a package has this file as `licenses/THIRD_PARTY_NOTICES.md`). If it imports
`imgui.plot`, include those of ImPlot and cimplot (`licenses/implot.txt`,
`licenses/cimplot.txt`). On Windows and macOS also include GLFW's notice
(`licenses/glfw.txt`, as the zlib licence asks of source distributions and
appreciates elsewhere), the FreeType credit above (`licenses/freetype-FTL.txt`) and the
notices of FreeType's `fthash.c` and of the SDL_GameControllerDB gamepad mappings in
GLFW (below). On Windows include the winpthreads notice
(below). On Linux include FreeType's notice too if you ship its library.

## Notice texts

The notices that the components above require in copies of the software and that are
not in a `LICENSE` file of their own.

### ProggyClean (Dear ImGui's default font)

From `imgui_draw.cpp`: "MIT License / Copyright (c) 2004, 2005 Tristan Grimmer"
(https://github.com/bluescan/proggyfonts).

```
Copyright (c) 2004, 2005 Tristan Grimmer

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### ProggyForever (minimal subset)

From `imgui_draw.cpp`: "MIT license / Copyright (c) 2026 Disco Hello, Copyright (c)
2019,2023 Tristan Grimmer" (https://github.com/ocornut/proggyforever).

```
Copyright (c) 2026 Disco Hello
Copyright (c) 2019,2023 Tristan Grimmer

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### Khronos OpenGL header excerpt

From `backends/imgui_impl_opengl3_loader.h`: "Copyright 2013-2020 The Khronos Group Inc.
SPDX-License-Identifier: MIT". The rest of that file, the loader itself, was generated
by gl3w (imgl3w, https://github.com/dearimgui/gl3w_stripped) and is in the public domain
("This is free and unencumbered software released into the public domain."), which
requires no notice.

```
Copyright 2013-2020 The Khronos Group Inc.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### Joyo and Jinmeiyo Kanji lists (CC BY 4.0)

The Japanese glyph ranges (`GetGlyphRangesJapanese`, in `imgui_draw.cpp`) are derived
from the List of Joyo Kanji by the Agency for Cultural Affairs
(https://www.bunka.go.jp/kokugo_nihongo/sisaku/joho/joho/kijun/naikaku/kanji/) and the
List of Jinmeiyo Kanji by the Ministry of Justice (http://www.moj.go.jp/MINJI/minji86.html),
official information of the government agencies of Japan, available under the Creative
Commons Attribution 4.0 International licence
(https://creativecommons.org/licenses/by/4.0/legalcode). Dear ImGui reduced them to code
point ranges (generated by https://github.com/vaiorabbit/everyday_use_kanji).

### SDL_GameControllerDB gamepad mappings in GLFW (Windows and macOS)

GLFW compiles its default gamepad mappings (`src/mappings.h`, included by `input.c`)
into `libglfw3.a`. All of them that are not labelled GLFW are copied from the
SDL_GameControllerDB project (https://github.com/mdqinc/SDL_GameControllerDB); from
`src/mappings.h`: "All gamepad mappings not labeled GLFW are copied from the
SDL_GameControllerDB project under the following license:"

```
Simple DirectMedia Layer
Copyright (C) 1997-2013 Sam Lantinga <slouken@libsdl.org>

This software is provided 'as-is', without any express or implied warranty.
In no event will the authors be held liable for any damages arising from the
use of this software.

Permission is granted to anyone to use this software for any purpose,
including commercial applications, and to alter it and redistribute it
freely, subject to the following restrictions:

1. The origin of this software must not be misrepresented; you must not
   claim that you wrote the original software. If you use this software
   in a product, an acknowledgment in the product documentation would
   be appreciated but is not required.

2. Altered source versions must be plainly marked as such, and must not be
   misrepresented as being the original software.

3. This notice may not be removed or altered from any source distribution.
```

### FreeType's fthash.c (Windows and macOS)

```
Copyright 2000 Computing Research Labs, New Mexico State University
Copyright 2001-2015
  Francesco Zappa Nardelli

Permission is hereby granted, free of charge, to any person obtaining a
copy of this software and associated documentation files (the "Software"),
to deal in the Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, sublicense,
and/or sell copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
THE COMPUTING RESEARCH LAB OR NEW MEXICO STATE UNIVERSITY BE LIABLE FOR ANY
CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT
OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR
THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

### winpthreads (Windows)

The `COPYING` file of mingw-w64's winpthreads
(https://github.com/mingw-w64/mingw-w64/blob/master/mingw-w64-libraries/winpthreads/COPYING):

```
Copyright (c) 2011 mingw-w64 project

Permission is hereby granted, free of charge, to any person obtaining a
copy of this software and associated documentation files (the "Software"),
to deal in the Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, sublicense,
and/or sell copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
DEALINGS IN THE SOFTWARE.


/*
 * Parts of this library are derived by:
 *
 * Posix Threads library for Microsoft Windows
 *
 * Use at own risk, there is no implied warranty to this code.
 * It uses undocumented features of Microsoft Windows that can change
 * at any time in the future.
 *
 * (C) 2010 Lockless Inc.
 * All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without modification,
 * are permitted provided that the following conditions are met:
 *
 *
 *  * Redistributions of source code must retain the above copyright notice,
 *    this list of conditions and the following disclaimer.
 *  * Redistributions in binary form must reproduce the above copyright notice,
 *    this list of conditions and the following disclaimer in the documentation
 *    and/or other materials provided with the distribution.
 *  * Neither the name of Lockless Inc. nor the names of its contributors may be
 *    used to endorse or promote products derived from this software without
 *    specific prior written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AN
 * ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
 * WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED.
 * IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT,
 * INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING,
 * BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
 * DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF
 * LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE
 * OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED
 * OF THE POSSIBILITY OF SUCH DAMAGE.
 */
```
