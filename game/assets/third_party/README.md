# 第三方素材

放**不是本仓库生成**的素材：素材库采购的、AI 生成的、外部作者授权的。

## 约定

- 原文件**原样存放**，不为了入库而重新编码或改响度——
  改动过的版本属于 `generated/`。
- 目录结构按用途分：`audio/`、`texture/`、`model/`…（用到哪层开哪层）。
- 用到仓库里的素材要**登记进对应的清单**，否则没有东西会引用它：
  音频是 `game/assets/generated/audio/manifest.json`
  （`python tools\audio_synth.py --add <wav> --id <id>`），
  模型是 `game/assets/generated/<组>/manifest.json`。

## 音频

`audio/` 是环境声素材的落位。清单里 `file` 字段是**相对 `game/assets/`** 的路径，
所以素材库音轨写 `third_party/audio/xxx.wav`，生成资产写 `generated/audio/xxx.wav`，
两者用同一套字段指过去——换来源只改这一个字段。

登记之后还要让某个分区指向它（改 `game/resources/audio/zones/zones.json`），
再重跑 `res://tools/build_audio_zones.gd`。详见
[`docs/audio.md`](../../docs/audio.md) §10。

**素材必须开循环且首尾相接**：环境声靠循环撑起整段体验，
接缝处「咔」一下就会被听见。`tools/check_audio_assets.py` 会检查这两件事。
