# Third-Party Notices

Cobblesmith is licensed under the MIT License (see [LICENSE](LICENSE)). This file tracks attribution and license notices for third-party packages and vendored agent skills used or distributed by this repository.

## Swift Package Dependencies

- **PhoneNumberKit** (`https://github.com/PhoneNumberKit/PhoneNumberKit`, `5.0.15`) — MIT License (linked in `SmithIdentity`, with `PhoneNumberKit_PhoneNumberKit.bundle` metadata packaged inside `Cobblesmith.app` and beside the standalone CLI).
- **platform-imessage** (`https://github.com/beeper/platform-imessage`, pinned exactly to `0.26.6`) — MIT License per its `license.txt` and `readme.md` (its `IMessage` and `PlatformSDK` products are linked in `CobbleMessages`, which transitively link `BetterSwiftAX` and `ExceptionCatcher`).
- **BetterSwiftAX** (`https://github.com/beeper/BetterSwiftAX`, `0.5.0`) — MIT License (transitive dependency of `beeper/platform-imessage`).
- **ExceptionCatcher** (`https://github.com/sindresorhus/ExceptionCatcher`, `2.2.1`) — MIT License (transitive dependency of `beeper/platform-imessage`).
- **swift-log** (`https://github.com/apple/swift-log`, `1.17.2`) — Apache License 2.0 (transitive dependency of `beeper/platform-imessage`; `NOTICE.txt` retained below).
- **swift-argument-parser** (`https://github.com/apple/swift-argument-parser`) — Apache License 2.0 with Runtime Library Exception.
- **FluidAudio** (`https://github.com/FluidInference/FluidAudio`, `0.18.5+`, resolved to `0.18.5`) uses the Apache License 2.0. `CobbleAudioRuntime` links it into the `cobble-ml` executable only, never into `cobble` or `Cobblesmith.app`, with the `Diarizer` trait. Default builds exclude the copyleft `LuxTtsG2pResources` (GPL-3.0-or-later / CC-BY-SA-4.0) and the prebuilt Rust `NemoTextProcessing.xcframework`; building `cobble-ml` with the opt-in `MLAudioTTS` trait (which turns on FluidAudio's `TTS` trait for `cobble speak` and the Model Listener's `POST /v1/audio/speech`) links `LuxTtsG2pResources` and `NemoTextProcessing.xcframework` (Apache-2.0) into that `cobble-ml` alone. `LuxTtsG2pResources` holds an English pronunciation lexicon generated with espeak-ng (GPL-3.0-or-later) over FrequencyWords word lists (CC-BY-SA-4.0); a person who builds with `--traits MLAudioTTS` accepts those terms for their own `cobble-ml`, and redistributing a `cobble-ml` built that way is subject to them. `cobble` and `Cobblesmith.app` build identically with or without the trait and never contain these resources. FluidAudio's `ThirdPartyLicenses/` also records the text-to-speech front ends (`LuxTtsEnglishG2P-LICENSE.md`, `NemoTextProcessing-LICENSE.md`, `JapaneseG2P-LICENSE.md`, `KokoroAneSpanishFrenchG2P-LICENSE.md`) and the Kokoro v3 generator graph adapted from `mattmireles/kokoro-coreml` (Apache-2.0, `KokoroANE-v3/NOTICE`). FluidAudio's `ThirdPartyLicenses/` records the bundled diarization dependencies, fastcluster (BSD-2-Clause) and VBx (Apache-2.0).
- **TSRP** (`https://github.com/mattt/TSRP`, `0.1.2`) uses the MIT License. `CobbleVoiceMemos` links TSRP for read-only access to Voice Memos.
- **Hummingbird** (`https://github.com/hummingbird-project/hummingbird`, `2.0.0+`) uses the Apache License 2.0, and **MultipartKit** (`https://github.com/vapor/multipart-kit`, `4.7.0+`) uses the MIT License. `CobbleModelListener` links them into the `cobble-ml` executable only. They bring Apache-2.0 transitive packages from the Swift server ecosystem (`swift-nio` and its companion packages, `swift-http-types`, `swift-crypto`, `swift-certificates`, `swift-asn1`, `swift-collections`, `swift-algorithms`, `swift-numerics`, `swift-atomics`, `swift-metrics`, `swift-distributed-tracing`, `swift-service-lifecycle`, `swift-async-algorithms`, and `async-http-client`).
- **swift-subprocess** (`https://github.com/swiftlang/swift-subprocess`, `1.0.2+`) — Apache License 2.0 (linked in `SmithSubprocess`, used by `cobble` and `CobblePhotos` for deadline-bounded child processes).

## Development and CI Tools

- **SwiftLint** (`https://github.com/realm/SwiftLint`, `0.65.1`) — MIT License (standalone linter used in development and CI; not linked into compiled binaries).

### PhoneNumberKit License

```text
The MIT License (MIT)

Copyright (c) 2018 Roy Marmelstein
Copyright (c) 2026 Bruno Guidolim and contributors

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

### platform-imessage License

```text
MIT License

Copyright (c) 2020-2023 Texts.com, 2023- Automattic Inc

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

### BetterSwiftAX License

```text
MIT License

Copyright (c) 2020- Texts.com (texts.com)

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

### ExceptionCatcher License

```text
MIT License

Copyright (c) Sindre Sorhus <sindresorhus@gmail.com> (https://sindresorhus.com)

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

### swift-log Notice (Apache License 2.0)

```text
The SwiftLog Project
====================

Please visit the SwiftLog web site for more information:

  * https://github.com/apple/swift-log

Copyright 2018, 2019 The SwiftLog Project

The SwiftLog Project licenses this file to you under the Apache License,
version 2.0 (the "License"); you may not use this file except in compliance
with the License. You may obtain a copy of the License at:

  https://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
License for the specific language governing permissions and limitations
under the License.

This product contains a derivation of the lock implementation and various
scripts from SwiftNIO (Apache License 2.0, https://github.com/apple/swift-nio).
```

### Apache License, Version 2.0 (swift-log, FluidAudio, FluidUse, and VBx)

```text
                                 Apache License
                           Version 2.0, January 2004
                        http://www.apache.org/licenses/

   TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION

   1. Definitions.

      "License" shall mean the terms and conditions for use, reproduction,
      and distribution as defined by Sections 1 through 9 of this document.

      "Licensor" shall mean the copyright owner or entity authorized by
      the copyright owner that is granting the License.

      "Legal Entity" shall mean the union of the acting entity and all
      other entities that control, are controlled by, or are under common
      control with that entity. For the purposes of this definition,
      "control" means (i) the power, direct or indirect, to cause the
      direction or management of such entity, whether by contract or
      otherwise, or (ii) ownership of fifty percent (50%) or more of the
      outstanding shares, or (iii) beneficial ownership of such entity.

      "You" (or "Your") shall mean an individual or Legal Entity
      exercising permissions granted by this License.

      "Source" form shall mean the preferred form for making modifications,
      including but not limited to software source code, documentation
      source, and configuration files.

      "Object" form shall mean any form resulting from mechanical
      transformation or translation of a Source form, including but
      not limited to compiled object code, generated documentation,
      and conversions to other media types.

      "Work" shall mean the work of authorship, whether in Source or
      Object form, made available under the License, as indicated by a
      copyright notice that is included in or attached to the work
      (an example is provided in the Appendix below).

      "Derivative Works" shall mean any work, whether in Source or Object
      form, that is based on (or derived from) the Work and for which the
      editorial revisions, annotations, elaborations, or other modifications
      represent, as a whole, an original work of authorship. For the purposes
      of this License, Derivative Works shall not include works that remain
      separable from, or merely link (or bind by name) to the interfaces of,
      the Work and Derivative Works thereof.

      "Contribution" shall mean any work of authorship, including
      the original version of the Work and any modifications or additions
      to that Work or Derivative Works thereof, that is intentionally
      submitted to Licensor for inclusion in the Work by the copyright owner
      or by an individual or Legal Entity authorized to submit on behalf of
      the copyright owner. For the purposes of this definition, "submitted"
      means any form of electronic, verbal, or written communication sent
      to the Licensor or its representatives, including but not limited to
      communication on electronic mailing lists, source code control systems,
      and issue tracking systems that are managed by, or on behalf of, the
      Licensor for the purpose of discussing and improving the Work, but
      excluding communication that is conspicuously marked or otherwise
      designated in writing by the copyright owner as "Not a Contribution."

      "Contributor" shall mean Licensor and any individual or Legal Entity
      on behalf of whom a Contribution has been received by Licensor and
      subsequently incorporated within the Work.

   2. Grant of Copyright License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      copyright license to reproduce, prepare Derivative Works of,
      publicly display, publicly perform, sublicense, and distribute the
      Work and such Derivative Works in Source or Object form.

   3. Grant of Patent License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      (except as stated in this section) patent license to make, have made,
      use, offer to sell, sell, import, and otherwise transfer the Work,
      where such license applies only to those patent claims licensable
      by such Contributor that are necessarily infringed by their
      Contribution(s) alone or by combination of their Contribution(s)
      with the Work to which such Contribution(s) was submitted. If You
      institute patent litigation against any entity (including a
      cross-claim or counterclaim in a lawsuit) alleging that the Work
      or a Contribution incorporated within the Work constitutes direct
      or contributory patent infringement, then any patent licenses
      granted to You under this License for that Work shall terminate
      as of the date such litigation is filed.

   4. Redistribution. You may reproduce and distribute copies of the
      Work or Derivative Works thereof in any medium, with or without
      modifications, and in Source or Object form, provided that You
      meet the following conditions:

      (a) You must give any other recipients of the Work or
          Derivative Works a copy of this License; and

      (b) You must cause any modified files to carry prominent notices
          stating that You changed the files; and

      (c) You must retain, in the Source form of any Derivative Works
          that You distribute, all copyright, patent, trademark, and
          attribution notices from the Source form of the Work,
          excluding those notices that do not pertain to any part of
          the Derivative Works; and

      (d) If the Work includes a "NOTICE" text file as part of its
          distribution, then any Derivative Works that You distribute must
          include a readable copy of the attribution notices contained
          within such NOTICE file, excluding those notices that do not
          pertain to any part of the Derivative Works, in at least one
          of the following places: within a NOTICE text file distributed
          as part of the Derivative Works; within the Source form or
          documentation, if provided along with the Derivative Works; or,
          within a display generated by the Derivative Works, if and
          wherever such third-party notices normally appear. The contents
          of the NOTICE file are for informational purposes only and
          do not modify the License. You may add Your own attribution
          notices within Derivative Works that You distribute, alongside
          or as an addendum to the NOTICE text from the Work, provided
          that such additional attribution notices cannot be construed
          as modifying the License.

      You may add Your own copyright statement to Your modifications and
      may provide additional or different license terms and conditions
      for use, reproduction, or distribution of Your modifications, or
      for any such Derivative Works as a whole, provided Your use,
      reproduction, and distribution of the Work otherwise complies with
      the conditions stated in this License.

   5. Submission of Contributions. Unless You explicitly state otherwise,
      any Contribution intentionally submitted for inclusion in the Work
      by You to the Licensor shall be under the terms and conditions of
      this License, without any additional terms or conditions.
      Notwithstanding the above, nothing herein shall supersede or modify
      the terms of any separate license agreement you may have executed
      with Licensor regarding such Contributions.

   6. Trademarks. This License does not grant permission to use the trade
      names, trademarks, service marks, or product names of the Licensor,
      except as required for reasonable and customary use in describing the
      origin of the Work and reproducing the content of the NOTICE file.

   7. Disclaimer of Warranty. Unless required by applicable law or
      agreed to in writing, Licensor provides the Work (and each
      Contributor provides its Contributions) on an "AS IS" BASIS,
      WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
      implied, including, without limitation, any warranties or conditions
      of TITLE, NON-INFRINGEMENT, MERCHANTABILITY, or FITNESS FOR A
      PARTICULAR PURPOSE. You are solely responsible for determining the
      appropriateness of using or redistributing the Work and assume any
      risks associated with Your exercise of permissions under this License.

   8. Limitation of Liability. In no event and under no legal theory,
      whether in tort (including negligence), contract, or otherwise,
      unless required by applicable law (such as deliberate and grossly
      negligent acts) or agreed to in writing, shall any Contributor be
      liable to You for damages, including any direct, indirect, special,
      incidental, or consequential damages of any character arising as a
      result of this License or out of the use or inability to use the
      Work (including but not limited to damages for loss of goodwill,
      work stoppage, computer failure or malfunction, or any and all
      other commercial damages or losses), even if such Contributor
      has been advised of the possibility of such damages.

   9. Accepting Warranty or Additional Liability. While redistributing
      the Work or Derivative Works thereof, You may choose to offer,
      and charge a fee for, acceptance of support, warranty, indemnity,
      or other liability obligations and/or rights consistent with this
      License. However, in accepting such obligations, You may act only
      on Your own behalf and on Your sole responsibility, not on behalf
      of any other Contributor, and only if You agree to indemnify,
      defend, and hold each Contributor harmless for any liability
      incurred by, or claims asserted against, such Contributor by reason
      of your accepting any such warranty or additional liability.

   END OF TERMS AND CONDITIONS

   APPENDIX: How to apply the Apache License to your work.

      To apply the Apache License to your work, attach the following
      boilerplate notice, with the fields enclosed by brackets "[]"
      replaced with your own identifying information. (Don't include
      the brackets!)  The text should be enclosed in the appropriate
      comment syntax for the file format. We also recommend that a
      file or class name and description of purpose be included on the
      same "printed page" as the copyright notice for easier
      identification within third-party archives.

   Copyright [yyyy] [name of copyright owner]

   Licensed under the Apache License, Version 2.0 (the "License");
   you may not use this file except in compliance with the License.
   You may obtain a copy of the License at

       http://www.apache.org/licenses/LICENSE-2.0

   Unless required by applicable law or agreed to in writing, software
   distributed under the License is distributed on an "AS IS" BASIS,
   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
   See the License for the specific language governing permissions and
   limitations under the License.
```

### VBx Apache License Notice

```text
Copyright 2021-2024 BUT Speech@FIT (original VBx project)

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.
```

### fastcluster BSD-2-Clause Notice

```text
Copyright:
  * Until package version 1.1.23: © 2011 Daniel Müllner <https://danifold.net>
  * All changes from version 1.1.24 on: © Google Inc. <https://www.google.com>
All rights reserved.

Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

  * Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
  * Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### TSRP MIT License

```text
Copyright 2026 Mattt (https://mat.tt)

Permission is hereby granted, free of charge, to any person obtaining a
copy of this software and associated documentation files (the "Software"),
to deal in the Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, sublicense,
and/or sell copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
DEALINGS IN THE SOFTWARE.
```

## Adapted Reference Patterns (SmithSQLite)

`SmithSQLite` adapts strictly read-only SQLite connection, snapshot, and schema discovery patterns from these upstream repositories, without linking either as a package dependency:

- **tijs/ladder** (`https://github.com/tijs/ladder`, `e48e8e800596bbb7529cd6b279bd76cf5dbc3f7a`) — Apache License 2.0 (`LadderKit`). Modified adaptations for read-only snapshot transactions and schema inspection live in `Sources/SmithSQLite/SmithSQLite.swift`, carrying a notice that Cobblesmith changed them (Apache-2.0 §4; full license text retained under *tijs/ladder (LadderKit) License* below).
- **omarshahine/apple-pim** (`https://github.com/omarshahine/apple-pim`, commit `ac0bcb57edc43c36242a73df81045ecac934cfb0`) — MIT License. Read-only connection and cached table-column discovery patterns (full license text retained under *omarshahine/apple-pim MIT License* below).

## Adapted Reference Patterns (CobblePhotos)

`CobblePhotos` adapts patterns from these upstream repositories, pinned at the tag or commit reviewed. It links none of them as a package dependency.

- **RhetTbull/osxphotos** (`https://github.com/RhetTbull/osxphotos`, `v0.78.1`) — MIT License. `Photos.sqlite` schema constants, face, search-index, comment, and reverse-geocoded place decoding used by the read-only SQLite reads.
- **tijs/ladder** (`https://github.com/tijs/ladder`, `e48e8e800596bbb7529cd6b279bd76cf5dbc3f7a`) — Apache License 2.0. `LadderKit` also informed the read-only SQLite patterns in `PhotosSQLiteStore.swift` and `PhotosSchemaResolver.swift`. Export path safety and coordination use adapted code. Modified adaptations live in `Sources/SmithCore/SmithPathSafety.swift` and `Sources/CobblePhotos/Export/PhotosExportCoordinator.swift`, which carry notices that Cobblesmith changed them (Apache-2.0 §4).
- **CVERInc/snapsift** (`https://github.com/CVERInc/snapsift`, `eac9a97cf9c7bd346d57bed03392e5997bd80f89`) — MIT License. iCloud download policy, PhotoKit image requests, caption access, and Album writes.
- **chrischall/swift-photos-automation** (`https://github.com/chrischall/swift-photos-automation`, `a98a692c663a972e2369fd450c1ceb4146cea5ff`) — MIT License. PhotoKit store and change-request patterns with lock-guarded state.
- **albireo3754/photosindex-macos** (`https://github.com/albireo3754/photosindex-macos`, `440679580fb3bf9d2ede31cb2be3858e0ae3195a`) — MIT License. PhotoKit asset materialization and export planning.
- **maximbilan/photos-macos-mcp** (`https://github.com/maximbilan/photos-macos-mcp`, `473003d1ff5d76f760f839554168b46b68dbf72c`) — MIT License. Geographic radius filtering, Photos authorization, and preview image export.
- **evg4b/PhotosImportChecker** (`https://github.com/evg4b/PhotosImportChecker`, `46f6f44f24b09036f38712bef4469e825f855e37`) — MIT License. Import duplicate detection against the Photo Library.
- **abentele/PhotosExporter** (`https://github.com/abentele/PhotosExporter`, `4e87eecb305727aebe8ec5c16ff6b3e60f25b81f`) — MIT License. `Photos.sqlite` access and metadata reading.

### RhetTbull/osxphotos License

```text
MIT License

Copyright (c) 2019-2026 Rhet Turnbull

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

### tijs/ladder (LadderKit) License

```text
                                 Apache License
                           Version 2.0, January 2004
                        http://www.apache.org/licenses/

   TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION

   1. Definitions.

      "License" shall mean the terms and conditions for use, reproduction,
      and distribution as defined by Sections 1 through 9 of this document.

      "Licensor" shall mean the copyright owner or entity authorized by
      the copyright owner that is granting the License.

      "Legal Entity" shall mean the union of the acting entity and all
      other entities that control, are controlled by, or are under common
      control with that entity. For the purposes of this definition,
      "control" means (i) the power, direct or indirect, to cause the
      direction or management of such entity, whether by contract or
      otherwise, or (ii) ownership of fifty percent (50%) or more of the
      outstanding shares, or (iii) beneficial ownership of such entity.

      "You" (or "Your") shall mean an individual or Legal Entity
      exercising permissions granted by this License.

      "Source" form shall mean the preferred form for making modifications,
      including but not limited to software source code, documentation
      source, and configuration files.

      "Object" form shall mean any form resulting from mechanical
      transformation or translation of a Source form, including but
      not limited to compiled object code, generated documentation,
      and conversions to other media types.

      "Work" shall mean the work of authorship, whether in Source or
      Object form, made available under the License, as indicated by a
      copyright notice that is included in or attached to the work
      (an example is provided in the Appendix below).

      "Derivative Works" shall mean any work, whether in Source or Object
      form, that is based on (or derived from) the Work and for which the
      editorial revisions, annotations, elaborations, or other modifications
      represent, as a whole, an original work of authorship. For the purposes
      of this License, Derivative Works shall not include works that remain
      separable from, or merely link (or bind by name) to the interfaces of,
      the Work and Derivative Works thereof.

      "Contribution" shall mean any work of authorship, including
      the original version of the Work and any modifications or additions
      to that Work or Derivative Works thereof, that is intentionally
      submitted to the Licensor for inclusion in the Work by the copyright owner
      or by an individual or Legal Entity authorized to submit on behalf of
      the copyright owner. For the purposes of this definition, "submitted"
      means any form of electronic, verbal, or written communication sent
      to the Licensor or its representatives, including but not limited to
      communication on electronic mailing lists, source code control systems,
      and issue tracking systems that are managed by, or on behalf of, the
      Licensor for the purpose of discussing and improving the Work, but
      excluding communication that is conspicuously marked or otherwise
      designated in writing by the copyright owner as "Not a Contribution."

      "Contributor" shall mean Licensor and any individual or Legal Entity
      on behalf of whom a Contribution has been received by the Licensor and
      subsequently incorporated within the Work.

   2. Grant of Copyright License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      copyright license to reproduce, prepare Derivative Works of,
      publicly display, publicly perform, sublicense, and distribute the
      Work and such Derivative Works in Source or Object form.

   3. Grant of Patent License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      (except as stated in this section) patent license to make, have made,
      use, offer to sell, sell, import, and otherwise transfer the Work,
      where such license applies only to those patent claims licensable
      by such Contributor that are necessarily infringed by their
      Contribution(s) alone or by combination of their Contribution(s)
      with the Work to which such Contribution(s) was submitted. If You
      institute patent litigation against any entity (including a
      cross-claim or counterclaim in a lawsuit) alleging that the Work
      or a Contribution incorporated within the Work constitutes direct
      or contributory patent infringement, then any patent licenses
      granted to You under this License for that Work shall terminate
      as of the date such litigation is filed.

   4. Redistribution. You may reproduce and distribute copies of the
      Work or Derivative Works thereof in any medium, with or without
      modifications, and in Source or Object form, provided that You
      meet the following conditions:

      (a) You must give any other recipients of the Work or
          Derivative Works a copy of this License; and

      (b) You must cause any modified files to carry prominent notices
          stating that You changed the files; and

      (c) You must retain, in the Source form of any Derivative Works
          that You distribute, all copyright, patent, trademark, and
          attribution notices from the Source form of the Work,
          excluding those notices that do not pertain to any part of
          the Derivative Works; and

      (d) If the Work includes a "NOTICE" text file as part of its
          distribution, then any Derivative Works that You distribute must
          include a readable copy of the attribution notices contained
          within such NOTICE file, excluding any notices that do not
          pertain to any part of the Derivative Works, in at least one
          of the following places: within a NOTICE text file distributed
          as part of the Derivative Works; within the Source form or
          documentation, if provided along with the Derivative Works; or,
          within a display generated by the Derivative Works, if and
          wherever such third-party notices normally appear. The contents
          of the NOTICE file are for informational purposes only and
          do not modify the License. You may add Your own attribution
          notices within Derivative Works that You distribute, alongside
          or as an addendum to the NOTICE text from the Work, provided
          that such additional attribution notices cannot be construed
          as modifying the License.

      You may add Your own copyright statement to Your modifications and
      may provide additional or different license terms and conditions
      for use, reproduction, or distribution of Your modifications, or
      for any such Derivative Works as a whole, provided Your use,
      reproduction, and distribution of the Work otherwise complies with
      the conditions stated in this License.

   5. Submission of Contributions. Unless You explicitly state otherwise,
      any Contribution intentionally submitted for inclusion in the Work
      by You to the Licensor shall be under the terms and conditions of
      this License, without any additional terms or conditions.
      Notwithstanding the above, nothing herein shall supersede or modify
      the terms of any separate license agreement you may have executed
      with Licensor regarding such Contributions.

   6. Trademarks. This License does not grant permission to use the trade
      names, trademarks, service marks, or product names of the Licensor,
      except as required for reasonable and customary use in describing the
      origin of the Work and reproducing the content of the NOTICE file.

   7. Disclaimer of Warranty. Unless required by applicable law or
      agreed to in writing, Licensor provides the Work (and each
      Contributor provides its Contributions) on an "AS IS" BASIS,
      WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
      implied, including, without limitation, any warranties or conditions
      of TITLE, NON-INFRINGEMENT, MERCHANTABILITY, or FITNESS FOR A
      PARTICULAR PURPOSE. You are solely responsible for determining the
      appropriateness of using or redistributing the Work and assume any
      risks associated with Your exercise of permissions under this License.

   8. Limitation of Liability. In no event and under no legal theory,
      whether in tort (including negligence), contract, or otherwise,
      unless required by applicable law (such as deliberate and grossly
      negligent acts) or agreed to in writing, shall any Contributor be
      liable to You for damages, including any direct, indirect, special,
      incidental, or consequential damages of any character arising as a
      result of this License or out of the use or inability to use the
      Work (including but not limited to damages for loss of goodwill,
      work stoppage, computer failure or malfunction, or any and all
      other commercial damages or losses), even if such Contributor
      has been advised of the possibility of such damages.

   9. Accepting Warranty or Additional Liability. While redistributing
      the Work or Derivative Works thereof, You may choose to offer,
      and charge a fee for, acceptance of support, warranty, indemnity,
      or other liability obligations and/or rights consistent with this
      License. However, in accepting such obligations, You may act only
      on Your own behalf and on Your sole responsibility, not on behalf
      of any other Contributor, and only if You agree to indemnify,
      defend, and hold each Contributor harmless for any liability
      incurred by, or claims asserted against, such Contributor by reason
      of your accepting any such warranty or additional liability.

   END OF TERMS AND CONDITIONS

   Copyright 2025 Tijs Teulings

   Licensed under the Apache License, Version 2.0 (the "License");
   you may not use this file except in compliance with the License.
   You may obtain a copy of the License at

       http://www.apache.org/licenses/LICENSE-2.0

   Unless required by applicable law or agreed to in writing, software
   distributed under the License is distributed on an "AS IS" BASIS,
   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
   See the License for the specific language governing permissions and
   limitations under the License.
```

### CVERInc/snapsift License

```text
MIT License

Copyright (c) 2026 snapsift contributors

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

### chrischall/swift-photos-automation License

```text
MIT License

Copyright (c) 2026 Chris Hall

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

### albireo3754/photosindex-macos License

```text
MIT License

Copyright (c) 2026 PhotosIndex contributors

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

### maximbilan/photos-macos-mcp License

```text
MIT License

Copyright (c) 2026 Maksym Bilan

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

### evg4b/PhotosImportChecker License

```text
MIT License

Copyright (c) 2026 Evgeny Abramovich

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

### abentele/PhotosExporter License

```text
MIT License

Copyright (c) 2021 Andreas Bentele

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

## Vendored and Adapted Repository Skills

- **`.agents/skills/repository-management/`** — Adapted from GitHub's *Introduction to Repository Management* (`https://github.com/skills/introduction-to-repository-management`), MIT License, © 2025 GitHub Skills.

## Adapted Source Donors (`CobbleReminders` and `CReminderKit`)

See [UPSTREAM_DONORS.md](UPSTREAM_DONORS.md) for the file-and-symbol harvest map across `CReminderKit`, `CobbleReminders`, and `SmithCore`.

- **viticci/remctl** (`https://github.com/viticci/remctl`, commit `074c9e63682f9225682c5ba3f4fed5870a8836bf`) — MIT License.
- **omarshahine/apple-pim** (`https://github.com/omarshahine/apple-pim`, commit `ac0bcb57edc43c36242a73df81045ecac934cfb0`) — MIT License.
- **johnmatthewtennant/reminderkit-cli** (`https://github.com/johnmatthewtennant/reminderkit-cli`, commit `00dca1caae350fcfb59ee4a6dfc6b93017b198ff`) — MIT License.
- **openclaw/remindctl** (`https://github.com/openclaw/remindctl`, commit `7cae240978216c871bfc4e2127e5256c8903baa6`) — MIT License.

### viticci/remctl MIT License

```text
MIT License

Copyright (c) 2026 RemCTL contributors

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

### omarshahine/apple-pim MIT License

```text
MIT License

Copyright (c) 2025 Omar Shahine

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

### johnmatthewtennant/reminderkit-cli MIT License

```text
MIT License

Copyright (c) 2026 John Matthew Tennant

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

### openclaw/remindctl MIT License

```text
MIT License

Copyright (c) 2026 Peter Steinberger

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

## Adapted Reference Patterns (CobbleMail)

`CobbleMail` adapts strictly read-only SQLite, `.emlx`/MIME, HTML-to-text, and Keychain-keyed contentless FTS5 patterns from these upstream repositories, pinned at the commit reviewed, without linking either as a SwiftPM package dependency:

- **mattt/Envelope** (`https://github.com/mattt/Envelope`, `fcc00e795966b7bec1fc45a3d0e93da927b2ffc6`) — MIT License. Store discovery, read-only WAL access, connection admission, and `.emlx` / MIME parsing.
- **mp-consulting/apple-mail-mcp** (`https://github.com/mp-consulting/apple-mail-mcp`, `82df0e3d7a407a2863b587b43782b922ca73f328`) — MIT License. Mailbox URL interpretation, localized Mailbox role detection, label membership, Email metadata joins, local attachment layout, offline HTML-to-text conversion, and the Keychain-keyed contentless FTS5 full-body search index (`SipHash-2-4` word, bigram, and prefix token scheme).

### mattt/Envelope License

```text
Copyright 2026 Mattt (https://mat.tt)

Permission is hereby granted, free of charge, to any person obtaining a
copy of this software and associated documentation files (the "Software"),
to deal in the Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, sublicense,
and/or sell copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
DEALINGS IN THE SOFTWARE.
```

### mp-consulting/apple-mail-mcp License

```text
MIT License

Copyright (c) 2026 Mickael Palma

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

## Adapted Reference Patterns (CobbleNotes)

`CobbleNotes` and `CNotesScriptingBridge` adapt patterns from these MIT-licensed projects onto Apple system frameworks and internal modules, with no new package dependency (see [ADR 0014](docs/adr/0014-split-notes-between-sqlite-reads-and-public-notes-writes.md) and [UPSTREAM_DONORS.md](UPSTREAM_DONORS.md)).

- **TopoText** (`https://github.com/mattt/TopoText`, `0.4.1`, commit `2d0172dd480c43da0f0ce4eab5d37e7dd8a2d13c`): note, table, and schema decoding.
- **notes-cli** (`https://github.com/Ehrax/notes-cli`, commit `29dfcf2d40f2194e859db6e817052c2849510590`): Objective-C `ScriptingBridge` note creation.
- **iMCP** (`https://github.com/mattt/iMCP`, commit `7afac2669d005fa37351c498ec8bdf04e9d1b7c5`): search budgets, link status, and HTML escaping.
- **apple-notes-mcp** (`https://github.com/sweetrb/apple-notes-mcp`, commit `9afde30ad9e656059732df0fb6c9adc1482e5ee6`): audio recording transcript decoding, inline hashtag and note-link handling, and local attachment path resolution.

### mattt/TopoText License

```text
Copyright 2026 Mattt (https://mat.tt)

Permission is hereby granted, free of charge, to any person obtaining a
copy of this software and associated documentation files (the "Software"),
to deal in the Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, sublicense,
and/or sell copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
DEALINGS IN THE SOFTWARE.
```

### Ehrax/notes-cli License

```text
MIT License

Copyright (c) 2026 Alexander Rasputin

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

## Adapted Reference Patterns (CobblePhone)

[mattt/iMCP](https://github.com/mattt/iMCP/tree/7afac2669d005fa37351c498ec8bdf04e9d1b7c5), commit `7afac2669d005fa37351c498ec8bdf04e9d1b7c5`, MIT License, Copyright (c) 2025 Mattt. `CobblePhone` adapts Call History and Voicemail reference patterns from `App/Services/Phone.swift`, `App/Services/Voicemail.swift`, and `App/Services/VoicemailStore.swift`.

### mattt/iMCP License

```text
Copyright 2025 Mattt (https://mat.tt)

Permission is hereby granted, free of charge, to any person obtaining a
copy of this software and associated documentation files (the "Software"),
to deal in the Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, sublicense,
and/or sell copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
DEALINGS IN THE SOFTWARE.
```

### sweetrb/apple-notes-mcp License

```text
MIT License

Copyright (c) 2025 Rob Sweet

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

## Adapted Source and Runtime-Downloaded Models (`CobbleMLModels`)

`CobbleMLModels` links into the `cobble-ml` executable only, never into `cobble` or `Cobblesmith.app`.

- **FluidInference/FluidUse** (`https://github.com/FluidInference/FluidUse`, `v0.4.0`, commit `b51f7adfbade197f0a9c802e34ba8a98cd4ecbc9`) — Apache License 2.0 (license text above; the upstream repository ships no `NOTICE` file). `Sources/CobbleMLModels/EmbeddingGemma2/` adapts its EmbeddingGemma 2 text manager, Gemma BPE tokenizer, and memory-mapped token-table loader (`EmbeddingGemma2Manager.swift`, `EmbeddingGemma2Tokenizer.swift`), and its audio and vision encoders (`EmbeddingGemma2Audio.swift`, `EmbeddingGemma2Vision.swift`: 10 s 16 kHz audio windows, 16 px image patches with 3x3 pooling and the `position_embeddings.f16` table, and the media-token entry points of the text manager) in `EmbeddingGemma2Media.swift` and `EmbeddingGemma2MediaService.swift`, pinned to `.cpuAndGPU` and loaded on demand from the model cache. `Sources/CobbleMLModels/SigLIP2/` adapts its SigLIP 2 manager, Gemma BPE tokenizer, PIL-matching image preprocessor, and config types (`SigLIP2Manager.swift`, `SigLIP2Tokenizer.swift`, `SigLIP2ImagePreprocessor.swift`, `SigLIP2Types.swift`), loading the text and image towers in two stages on `.cpuAndGPU` so the text tower is released before any image is scored. `Sources/CobbleMLModels/D3/` adapts its Decision 3.0 manager, prompt format, Qwen BPE tokenizer, and Qwen2-VL image preprocessing and vision-tower host math (`D3/D3Manager.swift`, `D3/D3Types.swift`, `Qwen/QwenBPETokenizer.swift`, `ClefVision/ClefImagePreprocessor.swift`, `ClefVision/ClefVisionHost.swift`), loading each size bucket on demand and evicting idle buckets instead of loading all six buckets eagerly. `ModelManifest.swift` and `ModelCacheManager` take the pinned Hugging Face repositories, revisions, and SHA-256 digests, and the download, verify, and compile pattern, from its `EmbeddingGemma2ModelStore.swift`, `SigLIP2ModelStore.swift`, and `D3ModelStore.swift`, storing caches under `~/Library/Caches/Cobblesmith/models/` and removing source `.mlpackage` bundles once compiled `.mlmodelc` models are verified. Each adapted source file names its origin in a header comment.
- **EmbeddingGemma 2 Text, Audio, and Vision weights** (`https://huggingface.co/FluidInference/embeddinggemma-2-coreml`, revisions `70fcf18f32c8cffc173fea982d5652d0bd1de8ea` for text, `c0fefd0ab4c1140ab35fb582ddbe51b4f93205e1` for audio, and `f9d567d5f36c0a98773cdba26034b8185a353834` for vision) — a Core ML conversion of Google's `google/embeddinggemma-2`. `cobble ml warm` (`--models embeddings-media` for audio and vision) or the first embedding request downloads the files to the user's Mac at runtime; this repository neither bundles nor redistributes them. Both model cards declare Apache License 2.0 (checked 2026-12-07), and the model cards remain the authority for the terms that apply to the downloaded weights.

## Runtime-Downloaded Model Licenses

`cobble-ml` downloads model weights to the user's Mac the first time a command needs them (or during `cobble ml warm`). This repository neither bundles nor redistributes any of them. The licenses below are the ones recorded in the model inventory of `docs/designs/cobble-ml-runtime.md` and, for the text-to-speech models, in FluidAudio `0.18.5`'s own documentation; each model card remains the authority for the terms that apply to the downloaded weights.

| Model | Role | Downloaded from | License of the weights |
| --- | --- | --- | --- |
| Parakeet Ultra | Speech-to-text for `cobble transcribe` and `POST /v1/audio/transcriptions` | `FluidInference/parakeet-ultra-coreml`, through FluidAudio | CC-BY-4.0 |
| Nemotron 3 | Speaker labels for `cobble transcribe --diarize` | `FluidInference/nemotron-3-diarization-coreml`, through FluidAudio's `Diarizer` trait | NVIDIA Open Model License |
| Phonon 31m (opt-in `MLAudioTTS`) | Default voice for `cobble speak` and `POST /v1/audio/speech` | `FluidInference/pocket-tts-coreml` (`phonon/phonon-31m-en`), through FluidAudio's `TTS` trait | Apache-2.0 |
| Kokoro v3 (opt-in `MLAudioTTS`) | `cobble speak --model kokoro-v3` | `FluidInference/kokoro-82m-coreml`, through FluidAudio's `TTS` trait | Apache-2.0 |
| EmbeddingGemma 2 Text | `POST /v1/embeddings` and the Semantic Index | `FluidInference/embeddinggemma-2-coreml` (pinned revision above) | Apache-2.0 per both model cards (see the entry above) |
| EmbeddingGemma 2 Audio and Vision | Opt-in media search (`cobble search index sync --include-media`) | `FluidInference/embeddinggemma-2-coreml` (pinned revisions above) | Apache-2.0 per both model cards (see the entry above) |
| SigLIP 2 Base-256 | Label Scores for `cobble photos score` | `FluidInference/siglip2-base-patch16-256-coreml`, revision `524a5a7d666f23002853831915cf1cc13734f73f` | Apache-2.0 |
| Decision 3.0 mini | `cobble classify` | `FluidInference/d3-coreml` (`mini/`), revision `31d0a53b53fcabba866acd261bb9209280098509` | Apache-2.0 |

The two text-to-speech models carry permissive weights. The copyleft terms of the `MLAudioTTS` trait come from the `LuxTtsG2pResources` data that FluidAudio's `TTS` trait links, described under FluidAudio above.

## Release Attribution Policy

Whenever a compiled release links an upstream library or metadata bundle under Apache-2.0 (without Swift's Runtime Library Exception), BSD, or MIT, add its license text and upstream `NOTICE` entries to this file before distributing binaries.
