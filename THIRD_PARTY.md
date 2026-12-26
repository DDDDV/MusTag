# Third-party sources

The following sources were explicitly approved by the user. TagLib, Chromaprint and utf8cpp were vendored from official tagged archives. The six audio decoder targets use unmodified source subsets of official releases. SMBClient was copied byte-for-byte from the existing NetMusic checkout. No third-party source files were modified in this task. Build configuration lives separately in `Native/Config` and `project.yml`.

`vendor-lock.json` records official archive URLs and archive SHA-256 values where applicable, local-copy provenance for SMBClient, and per-file hashes for the libraries in `Vendor/`. Xcode pins Adapty separately in [Package.resolved](MusTag.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved). `python3 scripts/verify-vendor.py` verifies the checkout without network access.

| Component | Version | Upstream archive | License |
| --- | --- | --- | --- |
| TagLib | 2.3.2 | https://codeload.github.com/taglib/taglib/tar.gz/refs/tags/v2.3.2 | LGPL / MPL 1.1 alternative licenses |
| Chromaprint | 1.6.2 | https://codeload.github.com/acoustid/chromaprint/tar.gz/refs/tags/v1.6.2 | LGPL 2.1 as a whole; component MIT notices retained |
| SMBClient | Pinned local snapshot (per-file hashes) | Existing NetPlayer/ThirdParty/SMBClient; no network download | MIT |
| Adapty and AdaptyUI | 4.8.0 | [Swift package](https://github.com/adaptyteam/AdaptySDK-iOS/tree/4.8.0) | [MIT and embedded notices](Sources/Resources/Licenses/Adapty.txt) |
| utf8cpp | 4.0.6 | https://codeload.github.com/nemtrif/utfcpp/tar.gz/refs/tags/v4.0.6 | Boost Software License 1.0 |
| libogg | 1.3.6 | [Official archive](https://downloads.xiph.org/releases/ogg/libogg-1.3.6.tar.gz) | [BSD-3-Clause](Sources/Resources/Licenses/Ogg.txt) |
| libvorbis (including libvorbisfile) | 1.3.7 | [Official archive](https://downloads.xiph.org/releases/vorbis/libvorbis-1.3.7.tar.gz) | [BSD-3-Clause](Sources/Resources/Licenses/Vorbis.txt) |
| libopus | 1.6.1 | [Official archive](https://downloads.xiph.org/releases/opus/opus-1.6.1.tar.gz) | [BSD-3-Clause with BSD-2-Clause components](Sources/Resources/Licenses/Opus.txt) |
| libopusfile | 0.12 | [Official archive](https://downloads.xiph.org/releases/opus/opusfile-0.12.tar.gz) | [BSD-3-Clause](Sources/Resources/Licenses/OpusFile.txt) |
| WavPack | 5.8.1 | [Official archive](https://github.com/dbry/WavPack/releases/download/5.8.1/wavpack-5.8.1.tar.xz) | [BSD-3-Clause](Sources/Resources/Licenses/WavPack.txt) |
| Monkey’s Audio SDK | 13.50 | [Official archive](https://monkeysaudio.com/files/MAC_1350_SDK.zip) | [BSD-3-Clause](Sources/Resources/Licenses/MonkeysAudio.txt) |

TagLib links Apple's system zlib. Chromaprint uses Apple's Accelerate/vDSP FFT and the resampler already included by upstream. No additional FFT, FFmpeg distribution, CMake installation, or package-manager dependencies are needed for this Xcode project.

The six new static targets support Ogg Vorbis, Ogg Opus, single-file WavPack (PCM and DSD), and Monkey’s Audio. MusTag decodes DSF locally. Apple frameworks decode MP3, FLAC, M4A, WAV and AIFF. Each new target has isolated headers and definitions. The decoder targets build from local files without fetching codecs or linking FFmpeg. Opusfile uses local-file callbacks with HTTP and OpenSSL disabled.

BSD-2-Clause and BSD-3-Clause allow proprietary commercial distribution. Binary redistributions must reproduce the relevant copyright notices, license conditions and disclaimers in accompanying materials. BSD-3-Clause also limits use of contributor names for endorsement. These BSD licenses do not require disclosure of MusTag’s own source. The CELT/KISS FFT and other individual notices in the libopus checkout are included with the main license in Settings → Open-source licenses → Opus. [BSD-2-Clause](https://opensource.org/license/bsd-2-clause) · [BSD-3-Clause](https://opensource.org/license/bsd-3-clause) · [Opus upstream licensing](https://opus-codec.org/license/).

The new subsets omit release binaries, command-line programs, separate encoders, and nonessential code with other licenses. In particular, the Vorbis encoder-only `lpc.c` and the Monkey’s Audio SDK’s separately licensed MD5 implementation are excluded. Where the SDK references its digest interface, the project supplies an adapter to Apple CommonCrypto in `Native/Config/MonkeysAudio`. The vendor files are byte-identical to their releases. All six offline notices are available in the App’s Settings. The existing TagLib and Chromaprint license obligations apply independently. The LGPL text bundled for TagLib is also the version referenced by Chromaprint. Binary distribution requires satisfying the applicable source/relinking obligations.

## Adapty

The app links the `Adapty` and `AdaptyUI` products from one official Swift package. The first resolution needs network access. The SDK builds its own supporting targets, including UIBuilder, Logger and Codable with the bundled simdjson 4.4.2. The [offline notices](Sources/Resources/Licenses/Adapty.txt) include the SDK license, [simdjson MIT license](https://github.com/simdjson/simdjson/blob/v4.4.2/LICENSE-MIT) and embedded attribution. The package supplies its own privacy manifests. See [purchase configuration](ADAPTY.md) for activation in Debug and Release, lifetime access and sandbox testing.

## Audio fixtures and verification

The legacy MP3, FLAC and M4A fixtures and the RF64, leading-ID3 APE, multiplexed Ogg and malformed container fixtures come from TagLib’s upstream test corpus. `sample.mp3` comes from `bladeenc.mp3`, and `truncated.mp3` from the deliberately incomplete `lame_cbr.mp3`. Editing tests work on temporary copies.

The seven new `sample.*` files contain 18-second synthesized, non-silent tones. `dsd.wv` is the WavPack encoding of the DSD128 fixture. The short files under `Tests/Fixtures/PCM` carry known amplitudes for 8-, 16-, 24- and 32-bit integer decoding in WavPack and Monkey’s Audio, and 32-bit floating-point decoding in WavPack. Fixture encoders are development tools only. Audio fixtures are included in the test bundle and excluded from the release App.

The six downloaded archive hashes and all 394 new vendored files were checked against the official releases. The full offline lock covers 1,501 files. All 333 unit tests and all 38 UI cases passed on iOS 18.6, including offline navigation to each new notice. Simulator and unsigned device build measurements and physical-device checks are recorded in the [multi-format validation results](README.md#多格式验证2026-11-28).

AcoustID is an external recognition service. Commercial API use has separate terms.

The WebDAV, FTP, SMB adapter, music-server and WiFi receiver implementations reference the user-provided NetMusic project. For these networking features, SMBClient is the linked third-party component. Its original Package.swift, Sources, Tests and notices are retained unchanged. No libcurl, FFmpeg, GRDB or cloud-provider dependency was added.
