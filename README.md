# PawLive cafe assets

给 GPU.ai **job** 用的输入仓库。job 起的是全新机器、拿不到本机文件，也 clone 不了私有库，
所以把作业需要的东西放在这个**公开**仓库里，job 启动时 `git clone --depth 1` 取走。

> 这是**物料中转站**，不是产品代码。产品代码在 [JOJO-5/pawlive](https://github.com/JOJO-5/pawlive)。

## 里面有什么

| 文件 | 说明 | 来源 |
|---|---|---|
| `daxiong-cafe-keyframe-*.png`（6 张） | 咖啡馆场景的角色关键帧：中性基座 / 害羞 / 歪头 / 眯眼吐舌 / 张嘴大笑 / 双爪求抱抱 | **全部是 AI 生成的图**（图像模型编辑，以中性基座为参考做表情局部编辑） |
| `daxiong-h3-api.json` | MiniMax-H3 的 ComfyUI API 工作流（13 节点） | 本项目 |
| `daxiong_h3_cafe_actions_v3/v5/v6_toast.json` | 动作表：动作 id、prompt、参考帧、guide 帧、`frames`、种子、分辨率 | 本项目 |
| `run_h3_cafe_actions.py` | 跑动作表的脚本（含分辨率 32 对齐校验） | 本项目 |
| `h3_cafe_job.sh` / `h3_cafe_bootstrap.sh` | 远端作业主体与薄壳 | 本项目 |

## 里面**没有**什么（重要）

- **没有真实照片**、没有家里环境的原始拍摄素材（那批只在 `D:/tmp/pawlive-refs/`，不入任何仓库）
- 没有账号凭据、cookie、推流密钥
- 没有模型权重（权重在 job 机器上从 HuggingFace 现下）
- 没有第三方源码副本

已经用 `gh api .../git/trees/main?recursive=1` 逐项核对过：全部条目就是上面那张表，14.4 MB。

## 为什么是公开的

GPU.ai 的 job 容器里没有本项目的凭据，`git clone` 一个私有库会直接失败。
公开是**为了让它能被匿名 clone**，代价是这些 AI 生成的关键帧对外可见 —— 已确认其中不含私人素材，
所以才选择公开而不是把凭据塞进 job。

如果你想收掉它：`gh repo delete JOJO-5/pawlive-cafe-assets`。删掉之后只是下次跑 job 前要重建一次
（`docs/h3-job-pipeline.md` 有完整步骤），不影响任何已产出的素材 —— 成片都在主仓库
`experiments/player/videos/cafe/` 里。

## 作业侧的硬闸门

`h3_cafe_bootstrap.sh` 在 clone 之后会先验四件事，缺一件就退出，避免拿旧输入白跑几小时：

| 闸门 | 退出码 |
|---|---|
| 动作表文件存在 | 31 |
| 动作表里有 `"width": 768` | 32 |
| 动作表里有 `idle-v1` | 33 |
| 客户端等待已放宽到 3600 s | 34 |
| smoke 用的是 `idle-v1` | 35 |
| 作业脚本没有 CRLF 行尾 | 36 |
| 动作表缺 `riskLevel` 之外的必填项 / 未匹配到 glob | 38 |
| 一条都没产出（`ALL_DONE clips=0`） | 41 |

失败时**不要只看 job 的 `status`**：曾经出现过 `succeeded` 但 `clips=0`（渲染全失败、循环照常退 0）。
判据是 `ALL_DONE clips=N` 且 N 等于期望条数。
