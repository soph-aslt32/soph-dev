# フォント

このフォルダ以下の `*.zip` に入っているフォントを、`install.bat`（`install_fonts.ps1`）が自分のユーザーにインストールします。

## 同梱フォントとライセンス

| フォント | バージョン | 入手元 | ライセンス |
|---|---|---|---|
| Bizin Gothic（Bizin Gothic / Bizin Gothic Discord / Bizin Gothic NF / Bizin Gothic Discord NF） | v0.0.4 | <https://github.com/yuru7/bizin-gothic> | SIL Open Font License 1.1 |

### Bizin Gothic

BIZ UDゴシックと Inconsolata を合成したプログラミング向けフォントです。

**同梱ファイル（`bizin-gothic/`）**

| ファイル | 内容 |
|---|---|
| `BizinGothic_v0.0.4.zip` / `BizinGothicDiscord_v0.0.4.zip` / `BizinGothicNF_v0.0.4.zip` | 公式リリース v0.0.4 の zip（改変なし） |
| `LICENSE` | Bizin Gothic のライセンス（公式リポジトリの `LICENSE` をそのまま同梱） |
| `source_fonts/biz-ud-gothic/LICENSE` | 合成元 BIZ UDゴシックのライセンス（公式リポジトリの同名ファイルをそのまま同梱） |
| `source_fonts/inconsolata/LICENSE` | 合成元 Inconsolata のライセンス（公式リポジトリの同名ファイルをそのまま同梱） |

**著作権表示**（フォントファイル内の記載）

```LICENSE
[Inconsolata]
Copyright 2006 The Inconsolata Project Authors https://github.com/googlefonts/Inconsolata

[BIZ UDGothic]
Copyright 2022 The BIZ UDGothic Project Authors https://github.com/googlefonts/morisawa-biz-ud-gothic

[Nerd Fonts]
Copyright (c) 2014, Ryan L McIntyre https://ryanlmcintyre.com

[Bizin Gothic]
Copyright 2022 Yuko Otawara
```

**ライセンスの主な条件**（正式な内容は `LICENSE` を参照）

- フォント単体での販売はできない
- 再配布するときは、著作権表示とライセンス本文を一緒に配布する
- 改変したフォントに予約フォント名「Bizin Gothic」を使うことはできない（このリポジトリは改変せずに同梱している）

## フォントを追加するとき

1. `fonts/<フォント名>/` フォルダを作り、配布元の zip を置く
2. 同じフォルダに、配布元のライセンスファイル（`LICENSE`・`OFL.txt` など）を置く
3. この README の表に、バージョン・入手元・ライセンス・著作権表示を追記する
