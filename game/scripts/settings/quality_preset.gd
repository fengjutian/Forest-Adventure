class_name QualityPreset
extends Resource
## 一档画质预设（docs/quality-tiers.md）。
##
## **档位是一份声明**：这里只写「这一档要什么」，
## 由 `QualityManager` 把它落到引擎上（渲染参数、阴影、区块半径…）。
##
## 两类旋钮，分开对待：
## - **即时生效**：渲染缩放、MSAA、阴影、区块半径、生成预算。
##   玩家在设置里切档，下一帧就变。
## - **下次启动生效**：地形网格分段数。改了要重建全部区块，
##   运行中换会让地形「跳变」，所以只在启动时读。
##
## 三档是 `.tres` 资源（`game/resources/quality/`），不是写死在脚本里的常量——
## 调档位不用改代码。
##
## **为什么距离雾不在这里**：雾归 `WeatherController` 管（天气决定雾的颜色与浓度），
## 画质再管一次就是两个主人抢一个属性。
##
## **辉光与体积雾为什么在**：这两样是 2027-01-01 定的美术决策——
## 灯笼与营火是自发光材质却「不发光」，夜里的雾林没有光柱，
## 低多边形画面缺的就是这个。美术决策定了，它们才成为**真旋钮**：
## 声明了就得真生效，低档还必须能关掉（关不掉就不是旋钮，是死旋钮）。

## 档位 id。写进设置存档。
@export var preset_id: StringName = &""
## 界面上的名字。
@export var display_name: String = ""
## 显示顺序。小在前（低 → 高）。
@export var sort_order: int = 1

@export_group("渲染")
## 3D 渲染分辨率缩放。1.0 = 原生分辨率，0.7 = 渲染到 70% 再放大。
## **这是最有效的一个旋钮**：老机器的瓶颈几乎总是填充率。
@export_range(0.5, 1.0, 0.05) var resolution_scale: float = 1.0
## MSAA 采样数。0=关闭 2=2x 4=4x 8=8x。
@export_enum("0:关闭", "2:2x", "4:4x", "8:8x") var msaa: int = 4
## 平行光阴影。
@export var shadows_enabled: bool = true
## 阴影距离（米）。超过这个距离的东西不投阴影。
@export var shadow_distance: float = 60.0

@export_group("世界")
## 地形网格分段数。**下次启动生效**（改了要重建区块）。
@export var terrain_resolution: int = 40
## 地形区块半径（圈）。圈数越多看得越远，也越费。
@export_range(0, 8) var terrain_radius_chunks: int = 7
## 碰撞区块半径（圈）。比地形小：远处的地形不需要碰撞。
@export_range(0, 8) var collision_radius_chunks: int = 2
## 植被区块半径（圈）。这个直接决定画面里有多少棵树。
@export_range(0, 8) var vegetation_radius_chunks: int = 2
## 稀疏植被（远景树）半径（圈）。
@export_range(0, 8) var sparse_vegetation_radius_chunks: int = 5
## 每帧给区块生成的时间预算（毫秒）。
@export var build_budget_ms: float = 3.0

@export_group("效果")
## 辉光。灯笼、营火、窗内的暖光是自发光材质（亮度大于 1），
## 没有辉光它们就只是「亮着」，不发光。
@export var glow_enabled: bool = true
## 体积雾：雾里的光柱。低多边形画面最吃这个——它把几何的硬边柔掉。
##
## **它最贵**：多一遍 froxel 与一遍合成，所以只给高档。
@export var volumetric_fog_enabled: bool = false
## 命中粒子的规模比例（0~1）。1.0 = 完整效果，0.35 = 三成多一点。
##
## **这是低档省资源的一条真旋钮**：粒子的开销在 CPU 端的模拟，
## 数量直接决定成本。不接档位的话，低档和高档的命中效果一样重，
## 「低档省资源」就只是半句真话。
##
## 0 也不是「完全没有反馈」——真到 0 时仍留一粒：
## 命中反馈整个消失的话，玩家会以为箭根本没打中。
@export_range(0.0, 1.0, 0.05) var impact_particle_scale: float = 1.0
