# steam-rec-to-mp4

Steam の**ゲーム録画（Game Recording）**が保存する DASH 形式の `.m4s` 断片を、
一括で普通の **MP4** に**無劣化**変換する Windows 用スクリプトです。

*Losslessly batch-convert Steam Game Recording DASH (`.m4s`) folders into regular MP4 files, preserving metadata. English summary below.*

## 特徴

- **無劣化**: 再エンコードなし（`-c copy`）。画質・音質はそのまま、変換も高速
- **メタデータ保持**:
  - MP4 に録画日時（`creation_time`）・タイトル（ゲーム名 + 日時）・元フォルダ名を埋め込み
  - ファイルの作成日時/更新日時も録画日時に設定（エクスプローラーで撮影日順に並ぶ）
- **全自動**: Steam の設定から録画フォルダを自動検出。ゲーム名も appmanifest から自動取得
- **安全**: 元の m4s フォルダには一切書き込まない。録画中/破棄済みの不完全フォルダは自動スキップ
- **再実行安全**: 変換済みはスキップされるので「録画が溜まったらまた実行」だけでいい

## 必要なもの

- Windows 10/11（PowerShell 5.1 以降）
- [ffmpeg](https://ffmpeg.org/)（PATH に追加しておくか、`-FFmpeg` でパス指定）

## 使い方

**`convert.bat` をダブルクリック**するだけです。

黒いウィンドウに進行状況とサマリが表示され、MP4 は録画フォルダの隣の
`converted` フォルダに `<ゲーム名> <yyyy-MM-dd HH-mm-ss>.mp4` という名前で出力されます。

PowerShell から直接実行する場合:

```powershell
# 全部おまかせ（録画フォルダ自動検出）
.\Convert-SteamRec.ps1

# フォルダを指定する場合
.\Convert-SteamRec.ps1 -Source "D:\SteamRec\video" -Dest "D:\exports"

# 変換済みも作り直す
.\Convert-SteamRec.ps1 -Force
```

| パラメータ | 説明 | 既定値 |
|---|---|---|
| `-Source` | `bg_*` フォルダが並ぶ `video` フォルダ | Steam 設定から自動検出 |
| `-Dest` | MP4 の出力先 | `<録画フォルダ>\converted` |
| `-FFmpeg` | ffmpeg のパス | PATH から検索 |
| `-Force` | 変換済みも作り直す | オフ（スキップ） |

## 仕組み

Steam の録画は以下のような DASH 断片として保存されています:

```
<録画フォルダ>\video\bg_<appid>_<yyyymmdd>_<hhmmss>\
  ├ init-stream0.m4s          映像の初期化セグメント
  ├ init-stream1.m4s          音声の初期化セグメント
  ├ chunk-stream0-NNNNN.m4s   映像チャンク（約3秒ごと）
  ├ chunk-stream1-NNNNN.m4s   音声チャンク
  └ session.mpd               DASH マニフェスト
```

このスクリプトはストリームごとに `init` + チャンクを番号順にバイナリ連結し、
ffmpeg で無劣化 mux（`-c copy -movflags +faststart`）して 1 本の MP4 にします。
録画日時はフォルダ名から、ゲーム名は Steam ライブラリの `appmanifest_<appid>.acf` から取得します。

---

## English

Batch-converts Steam Game Recording DASH fragments (`.m4s`) to regular MP4 — lossless (`-c copy`, no re-encode). It auto-detects your recording folder from Steam's config, resolves game names from appmanifest files, embeds recording date/title metadata into the MP4, and sets file timestamps to the recording time. Source folders are never modified; incomplete (in-progress) recordings are skipped; re-running skips already-converted files.

**Usage:** install [ffmpeg](https://ffmpeg.org/) (in `PATH`), then double-click `convert.bat`, or run `.\Convert-SteamRec.ps1 [-Source <video dir>] [-Dest <out dir>] [-FFmpeg <path>] [-Force]`. Output goes to `<recording folder>\converted\<Game Name> <yyyy-MM-dd HH-mm-ss>.mp4`.

Note: script console messages are in Japanese.

## License

[MIT](LICENSE)
