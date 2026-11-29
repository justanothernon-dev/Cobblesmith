# Third-Party Notices

GrannySwift is licensed under the MIT License (see [LICENSE](LICENSE)). This file tracks attribution and license notices for third-party packages and vendored agent skills used or distributed by this repository.

## Swift Package Dependencies

- **PhoneNumberKit** (`https://github.com/PhoneNumberKit/PhoneNumberKit`, `5.0.15`) — MIT License (linked in `GrannyCore`, with `PhoneNumberKit_PhoneNumberKit.bundle` metadata packaged inside `Granny.app` and beside the standalone CLI).
- **platform-imessage** (`https://github.com/beeper/platform-imessage`, pinned exactly to `0.26.2`) — MIT License per its `license.txt` and `readme.md` (its `IMessage` and `PlatformSDK` products are linked in `GrannyMessages`, which transitively link `BetterSwiftAX` and `ExceptionCatcher`).
- **BetterSwiftAX** (`https://github.com/beeper/BetterSwiftAX`, `0.3.0`) — MIT License (transitive dependency of `beeper/platform-imessage`).
- **ExceptionCatcher** (`https://github.com/sindresorhus/ExceptionCatcher`, `2.2.1`) — MIT License (transitive dependency of `beeper/platform-imessage`).
- **swift-argument-parser** (`https://github.com/apple/swift-argument-parser`) — Apache License 2.0 with Runtime Library Exception.
- **SwiftLintPlugins** (`https://github.com/SimplyDanny/SwiftLintPlugins`) — MIT License (build-time plugin; not linked into compiled binaries).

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

## Vendored and Adapted Repository Skills

- **`.agents/skills/apple-notes/`** — Unedited skill from `sweetrb/apple-notes-mcp` (`https://github.com/sweetrb/apple-notes-mcp`), MIT License (full notice retained in `.agents/skills/apple-notes/LICENSE`).
- **`.agents/skills/repository-management/`** — Adapted from GitHub's *Introduction to Repository Management* (`https://github.com/skills/introduction-to-repository-management`), MIT License, © 2025 GitHub Skills.

## Release Attribution Policy

Whenever a compiled release links an upstream library or metadata bundle under Apache-2.0 (without Swift's Runtime Library Exception), BSD, or MIT, add its license text and upstream `NOTICE` entries to this file before distributing binaries.
