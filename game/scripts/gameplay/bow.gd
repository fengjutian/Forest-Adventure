class_name Bow
extends Node3D
## 弓箭（docs/combat-and-progression.md §1、§8）。
##
## 垂直切片只做弓这一种主武器：
##   - 右键瞄准：视野收窄、鼠标灵敏度降低
##   - 左键按住蓄力，松开射箭
##   - 蓄力消耗体力，体力不足就蓄不满
##   - 箭矢从背包扣除，打空就没有远程手段
##
## 第一人称表现（「人」的动作，而不是一把浮空的弓）：
##   - 左手扣在握把上、右手捏弦，双手都挂在弓身上
##   - 蓄力时弓弦折成 V 形、箭一起后移，右手跟着弦走
##   - 走路/冲刺时有持弓摆动，站定时有呼吸起伏，转视角有惯性滞后
##   - 落地、射击各有一记短促的下沉
##
## 只画到手腕附近：第一人称里伸出来的整条手臂只有「从画面底边插进来的两根管子」，
## 读起来比没有手臂更诡异。拉弦手留一截从手边伸出去、很快出画的袖子，
## 握弓手只留一截护腕（手臂本来就在镜头后面）——
## 有它们手才不是悬在画面里的方块，又不至于变成两根大锥子糊住半个屏幕。
##
## 视图模型单独打光：弓是画面边缘唯一的近景，
## 跟着场景的太阳走会一会儿刺眼一会儿漆黑（见下方 VIEW_MODEL_LAYER）。

signal fired(power: float)
signal fire_failed(reason: String)

@export var bow_item_id: StringName = &"bow"
## 箭矢伤害。
@export var damage: float = 32.0
## 蓄满所需时间（秒）。
@export var max_charge_time: float = 1.1
## 蓄力时每秒消耗的体力。
@export var stamina_per_second: float = 14.0
## 低于这个蓄力比例视为误触，不发射。
##
## 0.05 ≈ 60 FPS 下按住约 55 ms：正常的一次点击（80~150 ms）能射出一支
## 最小威力的箭，只有「点击画面捕获鼠标」那一下（1 帧）会被吞掉。
## 之前是 0.18（≈200 ms）——普通点击完全没反应，看起来就是「弓射不出来」。
@export var min_charge_to_fire: float = 0.05
## 瞄准时的视野角度。
@export var aim_fov: float = 55.0
## 瞄准时的鼠标灵敏度倍率。
@export var aim_sensitivity_scale: float = 0.45

# --- 手臂疲劳（docs/archery-and-realism.md §4 P0-1）---------------------------
#
# **无限箭最大的风险是玩家可以站着无脑连射**，所以代价必须从别处来：
# 瞄准本身要有成本。下面三个旋钮合成一个「稳不稳」的值，
# 它同时决定两件事：准星张开多少（看得见），箭实际飞偏多少（算数）。
#
# **散布必须真的作用在发射方向上**：
# 箭是朝屏幕中心那条射线发的（`_crosshair_point`），
# 只把准星画开而不改方向，等于给玩家看一个假的散布圈——
# 那不叫难度，那叫骗人。

## 满蓄力后还能举多久（秒）。超过就脱手：手臂撑不住，弓掉下来。
@export var fatigue_hold_seconds: float = 2.5
## 疲劳消退速度（每秒消掉多少，0~1）。
@export var fatigue_recovery: float = 0.55
## 疲劳带来的最大散布（度）。
@export var fatigue_spread_deg: float = 3.0
## 连射计数的时间窗（秒）。窗口外的射击不计入。
@export var recent_shot_window: float = 3.0
## 连射多少箭之后开始手抖。
@export var recent_shot_threshold: int = 3
## 手抖带来的最大散布（度）。
@export var recent_shot_spread_deg: float = 1.8
## 脱手后重新搭箭要多久（秒）。这段时间里射不出箭。
@export var drop_recovery_seconds: float = 0.6
## 垂下持弓时相对镜头的偏移与朝向。
##
## 弓挂在画面右下角、略微侧倾，视野中央完全让给准星。
## 弓要整个收在右三分之一里：之前弓太大又斜得厉害，
## 下半个弓臂掉出画面，只剩一根弦斜着划过整个屏幕。
@export var view_offset: Vector3 = Vector3(0.32, -0.26, -1.15)
@export var view_rotation_degrees: Vector3 = Vector3(4.0, 26.0, -16.0)
## 举弓瞄准时相对镜头的朝向。
##
## 这三个数是解出来的，不是随手填的。弓臂平面现在是 YZ 平面，
## 于是有一笔账必须算清楚：
##
##   - 弓臂鼓出去的那条弧能被看见多少，取决于视线离弓臂平面有多近：
##     视线正对着弓臂平面时弧最宽，视线贴着平面时弓退化成一根竖线；
##   - 箭在屏幕上的长度，取决于箭轴离视线有多近：
##     箭正对着视线时箭缩成一个点，横过来时箭最长。
##
## 这两件事被同一个旋钮锁死——弓转多少度，弓的弧和箭的长度同增同减。
## 转得太少（< 25°）弓就是那根竖棍（用户最开始抱怨的就是它），
## 转得太多箭就横穿整个屏幕、读起来像一根指着树的棍子。
##
##   - 偏航 -50°：弓的射击轴偏出相机轴 50°（朝右），
##     于是弓臂的弧看得见，箭也从左下斜着走向准星。
##   - 俯仰 +14°：箭往上抬 14°，准星落在箭的延长线上。
##     俯仰还有第二个作用：弓臂平面的法线跟着歪过来，
##     弓的「侧面轮廓」比纯偏航时看得更清楚。
##   - 横滚 +7°：弓略微侧倾，别正得像一根竖棍。
##
## **偏航角现在只管弓的轮廓**，箭在不在准星由下面的 aim_view_depth
## 和几何反解保证（见 _aim_offset）——两个旋钮不再抢同一个位置。
@export var aim_view_rotation_degrees: Vector3 = Vector3(14.0, -50.0, 7.0)
## 举弓时弓离相机多远（沿视线方向，负值 = 在相机前方）。
##
## 弓在画面上的**位置**不再手填，而是由「箭尖正好落在准星」反解：
## 给定弓的姿态和箭的长度，把弓的 x/y 平移解出来，
## 箭尖就正好在屏幕中心。
##
## 以前 x/y/z 三个数全是手调的，于是「弓臂弧线要看得见（偏航角）」
## 和「箭尖要落在准星（偏移）」被绑在同一个旋钮上：
## 想把弓转得更侧一点，就得重新凑偏移，两个要求互相掣肘。
## 现在偏航角只管轮廓，箭在准星由几何保证——两个旋钮彻底分开。
@export var aim_view_depth: float = -0.95
## 第一人称模型整体缩放。
##
## 弓按视图模型的尺寸（0.59 m 高的短弓）建模，1.0 时在 0.95 m 处
## 会占到屏幕高度的六成多、横在画面左三分之一——
## 加上左下方的偏移，最上端压在视线下沿、准星周围全让出来，
## 同时弓和手仍是同一套缩放，不会出现「小方块手」。
@export var view_scale: float = 0.90

## 视图模型单独占一个视觉层（第 19 层）。
##
## 场景里只有一盏太阳光：弓背对太阳时整把弓会变成一块黑影，
## 手里的东西必须永远看得清，所以给视图模型单独一套固定灯。
## 世界里的太阳与手电都被排除在这层之外
## （main.tscn 的 Sun / player.tscn 的 Flashlight 都设了 light_cull_mask = 524287），
## 否则弓会随时间变成白天刺眼、夜晚漆黑的一块板。
const VIEW_MODEL_LAYER := 1 << 19

## 弓本地坐标里的关键点。
##
## 弓的本地坐标只有一条铁律：**弓臂弧线、弓弦折线、箭轴三者共面，
## 这个平面是弓的本地 YZ 平面**，箭沿本地 -Z 射出，也就是躺在弓臂平面里。
##
## 之前弓臂弧线画在 XY 平面、箭却沿 Z 射出，
## 结果箭变成一根从弓侧面横穿出来的棍子——那不是弓，是矛。
##
## 本地坐标的语义：
##   -Z = 射击方向（朝向目标）
##    Y = 上
##    X = 弓臂平面的法线（弓臂的「厚度」方向）
##
## 沿射击轴排布（+Z 朝射手）：
##   弓把 z = 0.160 —— 比弓弦那条线靠射手 0.15 m，这就是弦高，
##                      真弓上弓把永远比弦更靠近射手；
##   弓弦 z = 0.010 —— 弓梢也在这条线上（弦就是连接两个弓梢的那条线）；
##   弓臂中段 z = -0.048 —— 朝目标方向鼓出去。
##
## 箭轴不在弓把的正中间，而是在它**上方 13 cm**（y = 0.095）——
## 真弓上箭就是搭在弓把上方的箭台上，弦的搭箭点也比握把高。
## 这一条还顺手解决了两件事：箭杆不会从弓把中间穿过去被吞掉一截；
## 握弓手（握在弓把下段）和拉弦手（在弦心、也就是箭尾高度）
## 在竖直方向自然拉开 13 cm，屏幕上不再糊成一坨。
const GRIP_POINT := Vector3(0.0, -0.035, 0.160)
## 箭的总长：箭尾在弦上，箭尖在本地 z = -0.5145。
##
## 「箭尖落在准星」的解算要用这个长度，所以它必须和
## PropKit._bow_arrow_parts 里箭杆的实际长度一致。
const ARROW_LENGTH := 0.5145
## 弓弦上下两端的端点**不再写死**：
## 它们接在弓梢上，而弓梢会因为受力弯曲转动，
## 所以端点每帧由弓臂节点的实际位置反算（见 _string_endpoints）。
## 弓梢的静止位置见 PropKit.bow_limb_tip_upper / _lower。
## 弓弦静止位置（也是箭尾位置）。
##
## 比弓弦那条线再往射手方向挪 1 cm：箭尾正好压在弦上，是搭箭的位置。
const NOCK_REST := Vector3(0.0, 0.095, 0.020)
## 满蓄力时弦被拉后的距离（弓本地单位）。
##
## 0.26 m 对应真实弓箭拉弦后的弦心行程：
## 之前只有 0.1 m，拉弦时右手几乎没动，
## 两只手挤在弓把附近，屏幕上就是「从弓上岔出两条虫腿」。
## 0.26 m 拉满之后，弦心比弓把还靠射手 0.12 m，
## 两只手在屏幕上也终于分得开（一个在左下，一个在右下）。
const MAX_DRAW := 0.26
## 举弓 / 收弓各要多久（秒）。
##
## 之前是「每帧朝目标 lerp 一点」——指数逼近，
## 看上去像弓自己在滑，不像是被举起来的。
## 改成显式的时长 + 缓动曲线之后：
##   举起 0.30 s（末端减速到位，像手臂把弓送到位）
##   放下 0.42 s（末端更慢，像把一件重东西搁下）
const RAISE_TIME := 0.30
const LOWER_TIME := 0.42
## 弓臂受力弯曲的角度（度，满蓄力时）。
##
## 低多边形做不出真正的弯曲（docs/archery-and-realism.md §P2-2），
## 这里用「弓臂绕肩转一个小角度」代替：
## 弓梢朝目标方向挪十来毫米，弓弦跟着弓梢走，
## 于是那根 V 形的弦在满弦时会稍微被拉扁——那就是「弓在被拉」的样子。
const LIMB_FLEX_DEGREES := 3.2
## 松弦后弓弦的阻尼摆动（docs/archery-and-realism.md §P2-2）。
##
## 真弦松手后会来回抖两下再停：弓弦有质量，被拉开后松手，
## 弦会冲过静止位置再荡回来。
## 这里用一个指数衰减的正弦：振幅按 e^(-k·t) 掉，频率固定。
const STRING_WOBBLE_AMPLITUDE := 0.026
const STRING_WOBBLE_HZ := 6.2
const STRING_WOBBLE_DAMPING := 3.2
## 拉弦手捏着弦 / 松开手的过渡时长（秒）。
##
## 这条状态必须独立于拉弦量：弓举起来但还没扣扳机时，
## 手是垂在弓把下方的（弦上搭着箭，但手不必一直搭在弦上）；
## 松手之后手也要从弦心撤回来。
##
## 之前手的位置只看 `_raise`（弓有没有举起来），
## 于是松手之后弦心塌回弓把上方，手跟着钉死在弦心——
## 屏幕上就是拉弦手压住握弓手、袖子竖成一条 90 px 宽的黑柱横在弓前面。
const HAND_GRAB_TIME := 0.10
const HAND_RETURN_TIME := 0.24
## 松手之后手还捏着弦多久：让弦先弹回弓把，再让手松开。
##
## 弦的弹回很快（拉弦量按 18/s 指数回落，约 0.1 s），
## 手要是立刻松开，那一瞬间手指和弦是分开的——
## 看起来像弦从手里滑出去了。
const HAND_RELEASE_HOLD := 0.12
## 拉弓弦声的循环通道名。
##
## **带名字是为了不和别的循环抢**：同时在响的循环还有箭矢破空。
const BOW_DRAW_CHANNEL := &"bow_draw"
## 持弓摆动幅度（米 / 度）。
const BOB_SIDE := 0.009
const BOB_UP := 0.006
const BOB_ROLL_DEGREES := 1.1
const SWAY_ROTATION_DEGREES := 2.2

## 双手在弓本地坐标里的摆放参数。
##
## 手模的约定（见 PropKit.make_player_hand）：
##   X = 被握住的那根杆的轴向
##   Z = 手腕朝向（小臂从这里伸出去）
##   +Y = 手指蜷过去的那一侧
##
## 握弓的左手握的是竖直的弓把 → 杆轴向 = 弓的本地 Y。
##
## 拉弦的右手捏的是弦心，但弦心处是**折角**：上弦段和下弦段的方向不一样，
## 弦在手里是「V」的尖。手的杆轴要取这个 V 的角平分线，
## 否则手指会横着穿过两根弦、读起来像掐住了一根铁丝。
## 角平分线 = 上弦段方向 + 下弦段方向（拉满时算出 (0, -0.16, -0.99)）。
const BOW_HAND_ROD := Vector3.UP
const BOW_HAND_WRIST := Vector3(0.0, -0.55, 0.83)
## 握弓手绕杆自转 22°：让指节稍稍转向镜头，能看见手在握东西。
const BOW_HAND_ROLL := 22.0
const STRING_HAND_ROD := Vector3(0.0, -0.16, -0.99)
const STRING_HAND_WRIST := Vector3(0.10, -0.86, 0.46)
## 拉弦手绕杆自转 52°：手指转向镜头这一侧，
## 于是拉弦手能看见手指勾着弦，而不是一块背对镜头的手背。
const STRING_HAND_ROLL := 52.0
## 拉弦手的手腕角：绕手腕方向转 30°，让弦和手斜着相交。
##
## 30° 是解出来的：转这个角度之后，手的杆轴（弦的方向）与视线接近垂直，
## 手指卷成的那道弧就几乎侧对相机，四根手指缩成并排的指节凸起，
## 不再是四道被摊平的弧（摊平时屏幕上就是一把梳子）。
## 再往上转，手就会开始把「指背」翻给镜头，反而更像手心。
const STRING_HAND_WRIST_ANGLE := 30.0
## 小臂从手腕伸出去的方向（**相机空间**）。
##
## 这两个数写在相机空间里是有意的：小臂要按「屏幕上往哪儿走」来定，
## 而不是按弓的本地坐标。写成弓本地坐标时，弓一转小臂就跟着拧，
## 最后两根袖子从弓上岔开，像两只虫腿。
##
## 相机空间的 -Z 是「朝目标方向」。握弓手的小臂朝那边伸，
## 于是这一截护腕在屏幕上几乎被自己的手挡住（朝视线方向的物体是高度
## 透视压缩的），读起来就是「手抓着弓」，而不是一根怼到镜头前的绿管子。
## 之前把它写成 +Z（小臂朝镜头背后伸），护腕整个转过来正对镜头，
## 屏幕上立刻多出一根 70 px 粗的绿柱子，比弓还抢眼。
##
## 拉弦手的袖子朝画面底边出画（略微朝镜头侧，出去得更快），
## 这一条要看得见小臂，玩家才看得出「有人在拉弦」。
##
## 朝镜头的那一维给得比较多（0.48），是为了让袖子尽快跑出画面：
## 袖子只要还留在画面里，它就会横穿弓身下半段，
## 比弓臂、比箭都宽，是画面上最抢眼的东西。
##
## **方向必须朝画面左下方，不能朝右下方。**
## 握弓手在弓把上、拉弦手在弦心，弦心在握弓手的**左上**方；
## 袖子一旦朝右下方伸，就会从握弓手身上压过去——
## 实测那截深色袖口正好盖在握弓手的手套上，
## 两只手在屏幕上糊成一团棕色的疙瘩。
## 朝左下方伸则从两只手之间的空隙直接出画，谁也不挡谁。
##
## 朝镜头的那一维要小（0.16）：袖子一旦大量朝镜头伸，
## 越靠近镜头的一端被透视放大得越厉害，
## 出画时那一截会摊成一大片（实测宽到 190 px），
## 比弓和箭加起来还抢眼。贴着画面往下走，宽度才匀得住。
const BOW_HAND_ARM := Vector3(-0.18, -0.42, -0.89)
const STRING_HAND_ARM := Vector3(-0.20, -0.90, 0.16)
## 手腕位置（手模本地坐标）：小臂从这儿开始接上袖子。
const WRIST_OFFSET := Vector3(0.0, 0.0, 0.045)

var _player: Player = null
## 背包只用来确认玩家身上有弓。箭矢无限供应，不再读背包的弹药
## （docs/archery-and-realism.md §2）。
var _inventory: Inventory = null
var _camera: Camera3D = null
## 弓是玩家子节点，_ready 早于 Player，不能用 _player.head（那时还没就绪）。
var _head: Node3D = null

var _view_root: Node3D = null
## 第三人称下关掉第一人称视图模型：否则手持弓和双手会浮在角色身前。
var _view_model_enabled: bool = true
## 视图模型专用 SubViewport：弓、弦、箭、双手都在它自己的 World3D 里渲染。
##
## 为什么要单独开一个视口：视图模型必须和世界彻底隔离，才能同时做到两件事——
##   1) 视图模型的零件之间能互相投影（手压着弓、箭压着弓把）；
##   2) 视图模型绝不往世界里投影（一把弓在雪地上留个影子非常出戏）。
##
## 这两件事在同一个 World3D 里是互斥的：
## Godot 4 的灯光**不按 light_cull_mask 过滤阴影投射者**（实测见 _add_mesh 的注释），
## 所以只要视图模型还在主世界里，开 cast_shadow 就会在世界里投出弓的影子。
var _view_viewport: SubViewport = null
## 视图模型专用相机：每帧抄主相机的位姿和 FOV，
## 让弓死死钉在屏幕原处（它是握在手里的，视角一动它不能跟着飘）。
var _view_camera: Camera3D = null
## 视图模型专用锚点：相机挂在它下面，每帧把主相机的全局变换写给它。
## 子视口里的节点没有 Node3D 父节点，全局变换的语义不可靠，
## 用「锚点的局部变换 = 主相机的全局变换」这条等式最稳。
var _view_anchor: Node3D = null
## 合成面片：把子视口渲染出来的画面贴回主画面。
var _view_quad: MeshInstance3D = null
## 视图模型专用 World3D（环境光就挂在它上面）。
var _view_world: World3D = null
var _bow_pivot: Node3D = null
## 弓身拆成三件：弓把 + 上下弓臂。
##
## 弓臂必须能绕自己的肩转（受力弯曲，§P2-2），
## 所以弓臂不能和弓把合成同一张网格——
## 合在一起就只能整把弓一起歪，读起来是「弓被旋转」而不是「弓臂被拉弯」。
var _bow_grip: MeshInstance3D = null
var _bow_limb_upper: MeshInstance3D = null
var _bow_limb_lower: MeshInstance3D = null
var _nocked_arrow: MeshInstance3D = null
var _string_top: MeshInstance3D = null
var _string_bottom: MeshInstance3D = null
var _left_hand: MeshInstance3D = null
var _right_hand: MeshInstance3D = null
## 左右小臂：与对应的手共用同一套基，
## 手的局部 -Y 就是小臂伸出去的方向，所以两者天然接得上。
var _left_arm: MeshInstance3D = null
var _right_arm: MeshInstance3D = null

var _charge: float = 0.0
var _charging: bool = false
var _aiming: bool = false
## 手臂疲劳 0~1。满蓄力后继续举弓会累积，松开后消退。
var _fatigue: float = 0.0
## 刚射出的箭数与最后一次射击的时间，用来算「连射手抖」。
var _recent_shots: int = 0
var _last_shot_at: float = 0.0
## 脱手剩余时间。> 0 时弓撑不起来，射不出箭。
var _drop_timer: float = 0.0
var _base_fov: float = 75.0
## 当前拉弦量（0 → MAX_DRAW），蓄力后平滑过渡，松手时快速回弹。
var _draw: float = 0.0

var _bob_time: float = 0.0
var _bob_weight: float = 0.0
var _sway: Vector2 = Vector2.ZERO
var _kick: float = 0.0
var _was_grounded: bool = true
var _prev_yaw: float = 0.0
var _prev_pitch: float = 0.0
## 举弓程度：0 = 垂弓，1 = 举弓瞄准。
var _raise: float = 0.0
## 举弓程度的目标（0/1）。和 _raise 分开是为了打断过渡时不会跳变。
var _raise_target: float = 0.0
## 松弦后弓弦的阻尼摆动：振幅（米）与相位。
var _string_wobble: float = 0.0
var _string_wobble_phase: float = 0.0
## 拉弦手捏着弦的程度：0 = 松开（垂在弓把下方），1 = 捏着弦心。
var _grab: float = 0.0
## 握弦程度的「行程」：0 → 1 的线性进度，缓动后才是 _grab。
## 分开存是为了让抬手/松手都能走同一条缓动曲线。
var _grab_phase: float = 0.0
var _grab_target: float = 0.0
## > 0 的这段时间里手继续捏着弦（弦先弹回弓把，见 HAND_RELEASE_HOLD）。
var _grab_hold: float = 0.0
## 弦上有没有搭着箭。
##
## 射出去的箭必须从视图模型里消失：箭已经飞走了，
## 弦上还挂着一支的话，屏幕上就是一支凭空往前滑的箭，
## 箭尖还会离开准星一大截（实测松手后偏出 180 px）。
## 重新扣扳机时再搭一支新的。
var _arrow_nocked: bool = true
## 拉弓的弦声起了没有（`Sfx` 的循环通道）。
var _draw_sound_started: bool = false


func _ready() -> void:
	_player = get_tree().get_first_node_in_group(&"player") as Player
	if _player == null:
		return
	_inventory = _player.get_node_or_null("Inventory") as Inventory
	_camera = _player.get_node_or_null("Head/Camera3D") as Camera3D
	_head = _player.get_node_or_null("Head") as Node3D
	if _camera == null:
		return
	_base_fov = SettingsManager.field_of_view
	_prev_yaw = _player.rotation.y
	_prev_pitch = _head.rotation.x if _head != null else 0.0

	_build_view_model()
	# 箭矢无限供应（docs/archery-and-realism.md §2），
	# 这里不需要监听背包变动，也不需要广播弹药数量。


## 设置基础视野（设置菜单改 FOV 时调用）。
##
## 瞄准是在 `_base_fov` 与 `aim_fov` 之间插值，所以改设置必须同时改这个基值——
## 只改相机的话，下一次瞄准/收弓会把视野拉回旧的 75。
func set_base_fov(value: float) -> void:
	_base_fov = clampf(value, 50.0, 110.0)
	if not is_aiming():
		_camera.fov = _base_fov


## 第一人称持弓：弓、弦、箭、双手，全部挂在弓上。
##
## 结构：
##   Camera3D
##   └── BowViewModel (Node3D)        摆动/呼吸/落地下沉都加在这一层
##       ├── BowViewLight             只照视图模型的一层补光
##       ├── BowPivot (Node3D)        弓的抬放与朝向
##       │   ├── BowFrame
##       │   ├── StringTop / StringBottom
##       │   └── LeftHand / RightHand
##       └── NockedArrow              单独挂在相机层，方向不跟着弓偏航
##
## 手挂在弓上而不是相机上：这样手和弓共用一套缩放，
## 手掌与握把的比例才是对的。
func _build_view_model() -> void:
	_build_view_viewport()

	_view_root = Node3D.new()
	_view_root.name = "BowViewModel"
	_view_root.visible = false
	# 挂在**子视口的相机**下面，不再挂主相机：
	# 视图模型整个活在子视口自己的 World3D 里，和世界零交互。
	_view_camera.add_child(_view_root)

	_bow_pivot = Node3D.new()
	_bow_pivot.name = "BowPivot"
	_bow_pivot.position = view_offset
	_bow_pivot.rotation_degrees = view_rotation_degrees
	_bow_pivot.scale = Vector3.ONE * view_scale
	_view_root.add_child(_bow_pivot)

	# 弓身拆成三件：弓把 + 上下弓臂。
	# 弓臂的网格外原点在**肩**上，节点摆到肩的位置，
	# 之后想让它受力弯曲，直接转这个节点就行（见 _update_limb_flex）。
	_bow_grip = _add_mesh(_bow_pivot, "BowGrip", PropKit.make_bow_grip())
	_bow_limb_upper = _add_mesh(_bow_pivot, "BowLimbUpper", PropKit.make_bow_limb_upper())
	_bow_limb_lower = _add_mesh(_bow_pivot, "BowLimbLower", PropKit.make_bow_limb_lower())
	_bow_limb_upper.position = PropKit.BOW_SHOULDER_UPPER
	_bow_limb_lower.position = PropKit.BOW_SHOULDER_LOWER

	var string_mesh := PropKit.make_bow_string()
	_string_top = _add_mesh(_bow_pivot, "StringTop", string_mesh)
	_string_bottom = _add_mesh(_bow_pivot, "StringBottom", string_mesh)

	# 两只手不是同一副手套：
	# 握弓手是握拳握杆（make_player_hand），
	# 拉弦手是「食指勾弦 + 其余三指收拳」的捏弦姿势
	# （make_player_draw_hand）——之前共用一个网格，
	# 屏幕上就是四根一样长的指头绕着一根细线，像抓住一根铁丝。
	var skin := Color(0.185, 0.10, 0.058)
	_left_hand = _add_mesh(_bow_pivot, "LeftHand", PropKit.make_player_hand(skin))
	_right_hand = _add_mesh(_bow_pivot, "RightHand", PropKit.make_player_draw_hand(skin))

	# 小臂：从画面底边斜插进来，给手一个锚点。
	# 没有它，两只手就是悬在空中的方块，怎么调都像贴图。
	# 袖子用偏橄榄的深色：深棕的袖子和弓把、箭杆是同一个颜色，
	# 三样东西糊在一起就分不出哪根是胳膊了。
	#
	# 两只手要不同长度：握弓手的手臂是向前伸直的，
	# 整条小臂在画面上只会是一根横穿的柱子，所以只留一截朝镜头背后伸的护腕；
	# 拉弦手的手臂才是从画面底边斜插出来的那一根。
	#
	# 袖子用偏冷的深灰褐：原来的橄榄绿在一片薄荷绿的森林里读起来像水管，
	# 而且和棕色手套、暖木色弓身完全不搭，像贴上去的一截零件。
	var arm_color := Color(0.086, 0.082, 0.068)
	var cuff_color := Color(0.135, 0.085, 0.050)
	_left_arm = _add_mesh(_bow_pivot, "LeftArm", PropKit.make_player_forearm(arm_color, cuff_color, 0.16))
	_right_arm = _add_mesh(_bow_pivot, "RightArm", PropKit.make_player_forearm(arm_color, cuff_color, 0.40))

	# 箭挂在相机层，不跟着弓一起偏航。
	# 跟着弓转的话箭会指向画面左后方，怎么调都不对。
	_nocked_arrow = _add_mesh(_view_root, "NockedArrow", PropKit.make_bow_nocked_arrow())

	_build_view_light()


## 视图模型的独立视口：自己的 World3D、自己的相机、自己的环境，
## 最后用一张全屏面片贴回主画面。
##
## 三层结构：
##   Camera3D（主）
##   ├── BowViewViewport (SubViewport)     自己的 World3D，只装视图模型
##   │   └── BowViewCamera (Camera3D)      每帧抄主相机的位姿和 FOV
##   │       └── BowViewModel → BowPivot … 弓、弦、箭、双手、小臂
##   └── BowViewQuad (MeshInstance3D)       把子视口的画面合成回主画面
##
## 三个容易踩的坑：
##   1) 子视口的相机没有 Node3D 父节点，set_global_transform 会被当成
##      「相对变换」，每帧累积一次误差，弓会越飘越远。
##      必须 set_as_top_level(true)，位姿才是绝对的。
##   2) 子视口的尺寸必须和主视口一致，否则子画面被拉伸。
##   3) 合成面片的尺寸必须按主相机的视锥算，否则画面被缩放。
func _build_view_viewport() -> void:
	_view_viewport = SubViewport.new()
	_view_viewport.name = "BowViewViewport"
	# 透明背景：只把弓本身合成回去，背景必须透出去
	_view_viewport.transparent_bg = true
	_view_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	# 抗锯齿要和主视口一致（project.godot 的 msaa_3d = 3 = MSAA 8X），
	# 不然弓的边缘比世界的边缘更毛糙，一眼就看出是贴上去的
	_view_viewport.msaa_3d = Viewport.MSAA_8X

	# 视图模型专用环境。
	#
	# 世界环境是运行时生成的（time_of_day.gd）：天空环境光 + FILMIC 色调映射
	# + 饱和度/对比度调整。色调映射和调整必须抄一份过来，
	# 否则合成回来的弓会比周围世界「亮一档」或「艳一档」，一眼露馅。
	#
	# 但环境光必须是**固定**的常量：弓是握在手里的东西，
	# 要永远看得清，不能半夜变黑、正午刺眼。
	# 所以这里用 AMBIENT_SOURCE_COLOR 写死一个近似天空的冷色，
	# 而不是像世界那样用 AMBIENT_SOURCE_SKY 跟着昼夜走。
	#
	# 强度 0.45 是量出来的，不是拍的：
	# 用重构前那张参考图当基线，在「弓自身轮廓」这块固定遮罩上逐档试，
	# 0.45 + 主光 0.50 时弓身平均色 (130,111,86)、手部局部对比度 21.7，
	# 参考图是 (115,105,90) 与 22.9 —— 亮度差 8%、对比度几乎一致。
	#
	# 环境光不能太大：环境光是**平光**，一大就把主光的定向性压平，
	# 手压弓把、箭压弓臂这些自投影就看不出来（实测环境光 0.90 时阴影几乎消失）。
	#
	# 用固定色而不是固定天空：子视口是透明背景，天空根本不会被渲染，
	# AMBIENT_SOURCE_SKY 在这里拿不到天空辐照度（实测：天空源的亮度
	# 完全不随天空颜色/强度变化，等于没生效）。
	var view_env := Environment.new()
	view_env.background_mode = Environment.BG_COLOR
	view_env.background_color = Color(0.62, 0.70, 0.78)
	view_env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	view_env.ambient_light_color = Color(0.62, 0.70, 0.78)
	view_env.ambient_light_energy = 0.45
	view_env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	view_env.adjustment_enabled = true
	view_env.adjustment_saturation = 1.06
	view_env.adjustment_contrast = 1.04

	# 环境光遮蔽：视图模型没有贴图，全靠顶点色和光影交代形体。
	# 搬进子视口后世界那套 SSAO（半径 2.2 m）跟不上了，
	# 但手指缝、弓臂与手交接处的暗部正是靠它才分得开——
	# 没有它四根手指会糊成一块连指手套（实测局部对比度从 22.6 掉到 20.8）。
	# 半径必须按视图模型的尺寸重新给：2.2 m 是世界尺度，
	# 在 0.5 m 长的弓上会把整把手糊成黑影。
	view_env.ssao_enabled = true
	view_env.ssao_radius = 0.10
	view_env.ssao_intensity = 2.0
	view_env.ssao_power = 1.5
	view_env.ssao_detail = 0.6
	view_env.ssao_light_affect = 0.2

	# 子视口必须有自己的 World3D，视图模型才能和世界的太阳/手电彻底断开。
	#
	# 注意 **own_world_3d = true 拿不到 world_3d**（实测：读出来是 null，
	# 没法挂 environment），所以这里自己 new 一个再赋值。
	var view_world := World3D.new()
	view_world.environment = view_env
	_view_world = view_world
	_view_viewport.world_3d = view_world
	_camera.add_child(_view_viewport)

	# 锚点：相机挂在它下面。
	#
	# 用锚点而不是直接把相机挂在 SubViewport 上，是为了避开
	# 「没有 Node3D 父节点时 global_transform 的语义」这个坑：
	# 每一帧只要写一句「锚点的局部变换 = 主相机的全局变换」，
	# 子视口里的相机位姿就一定和主相机一模一样。
	_view_anchor = Node3D.new()
	_view_anchor.name = "BowViewAnchor"
	_view_viewport.add_child(_view_anchor)

	_view_camera = Camera3D.new()
	_view_camera.name = "BowViewCamera"
	_view_camera.near = 0.02
	_view_camera.far = 20.0
	# 相机渲染哪几层（Camera3D 在 Godot 4 里叫 cull_mask，不叫 layers）。
	#
	# **这里必须带上第 0 层**，不能只写 VIEW_MODEL_LAYER：
	# 实测（game/tests/_probe_world.gd）Godot 4 的方向光/聚光/点光
	# 在子视口里照不到物体，只要**相机的 cull_mask 里没有第 0 层**就会整体失效——
	# 不管灯的 cull_mask 写的是第 19 层还是全部层，也不管灯挂不挂在相机下。
	# 9 组用例（层 0/1/2/18/19 各测一遍）100% 吻合这条规律：
	#   相机 cull_mask 含第 0 层 → 灯有效
	#   相机 cull_mask 不含第 0 层 → 灯完全不出力（画面只剩环境光）
	#
	# 子视口自己的世界里只有视图模型，多渲染第 0 层没有任何副作用。
	_view_camera.cull_mask = VIEW_MODEL_LAYER | 1
	_view_anchor.add_child(_view_camera)
	_view_camera.current = true

	# 合成面片：放在主相机正前方 1 m，尺寸每帧按主相机的视锥算。
	_view_quad = MeshInstance3D.new()
	_view_quad.name = "BowViewQuad"
	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)
	_view_quad.mesh = quad
	var mat := StandardMaterial3D.new()
	# 无光照：子视口已经算过一次光照和色调映射了，
	# 这里只做搬运，再被主场景的光照一遍就双重曝光了
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_texture = _view_viewport.get_texture()
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	# 关深度测试：视图模型永远画在世界之上。
	# 否则玩家贴到树干上时，弓会被树干整个挡住
	mat.no_depth_test = true
	mat.disable_fog = true
	# 透明物体里最后画：保证水、树叶这些半透明的世界物件不会盖住弓
	mat.render_priority = 127
	_view_quad.material_override = mat
	_view_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_view_quad.position = Vector3(0.0, 0.0, -1.0)
	_camera.add_child(_view_quad)


## 视图模型灯组：一盏主光 + 一盏轮廓光。
##
## 主光从相机后上方打过来，朝镜头的那一面才有立体感；
## 轮廓光从左后方压一层暗面，免得弓变成一张剪纸。
##
## 两盏灯都挂在**子视口的相机**下面——也就是活在视图模型自己的 World3D 里。
## 这样主场景的太阳和手电根本够不着它们（连 cull mask 都不用设），
## 弓的亮度从此只由这一组固定灯决定，白天黑夜一个样。
##
## 主光开阴影：子视口里只有视图模型自己，
## 所以这张阴影图里只有弓、弦、箭、双手——
## 手压着弓把、箭压着箭台，全都是真投影。
func _build_view_light() -> void:
	var key := DirectionalLight3D.new()
	key.name = "BowViewKeyLight"
	key.light_cull_mask = VIEW_MODEL_LAYER
	key.light_energy = 0.50
	key.light_color = Color(1.0, 0.97, 0.92)
	key.shadow_enabled = true
	# 阴影图用**单片正交**，覆盖相机前 2 m。
	#
	# 试过方向光默认的分级模式（4 级分片、4 m 范围），结果是**阴影几乎看不见**：
	# 分片把分辨率摊到 4 m 视距上，0.5 m 长的弓臂在阴影图里只剩几个像素，
	# 加上默认的偏移量，弓臂/手的自投影全被抹平了（和没开阴影几乎一样）。
	# 单片正交只覆盖 2 m，弓身上的阴影贴图密度高了十几倍，
	# 手压弓把、箭压弓臂这些交接处的暗部这才立得住。
	key.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	key.directional_shadow_max_distance = 2.0
	# 视图模型的零件只有 2~5 cm 厚，默认的偏移量会让阴影整体「浮」起来
	key.shadow_bias = 0.003
	key.shadow_normal_bias = 0.02
	key.rotation_degrees = Vector3(-30.0, 22.0, 0.0)
	_view_camera.add_child(key)

	var rim := DirectionalLight3D.new()
	rim.name = "BowViewRimLight"
	rim.light_cull_mask = VIEW_MODEL_LAYER
	rim.light_energy = 0.16
	# 轮廓光不能用冷色：视图模型里的暗色物件（袖子、皮手套）
	# 会被冷环境光染成青灰色，在暖调的森林里像贴上去的塑料。
	rim.light_color = Color(0.95, 0.94, 0.92)
	# 轮廓光不投影：它只负责勾边，
	# 两盏灯都投影的话暗面会被压得太死
	rim.shadow_enabled = false
	rim.rotation_degrees = Vector3(-8.0, -135.0, 0.0)
	_view_camera.add_child(rim)


func _add_mesh(parent: Node3D, node_name: String, mesh: Mesh) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	node.name = node_name
	node.mesh = mesh
	# 视图模型用自己那份材质（多一点点高光），不用全场共用的纯漫反射那份：
	# 没有高光的话弓臂、箭镞、弓弦全是平涂色块，读起来像贴在屏幕上的纸。
	node.material_override = PropKit.shared_view_model_material()
	node.layers = VIEW_MODEL_LAYER
	# 视图模型现在开投影了：零件之间要有真阴影（手压弓、箭压弓把）。
	#
	# 关键是**它已经不在主世界里了**——整个视图模型活在 SubViewport
	# 自己的 World3D 里，主场景的太阳和手电连碰都碰不到它，
	# 所以这里的投影不会变成雪地上一个漂浮的黑影。
	#
	# （对比：Godot 4 的灯光不按 light_cull_mask 过滤阴影投射者，
	#   所以只要视图模型还在主世界里，开 cast_shadow 就会在世界里投影。
	#   探针实测：cull_mask 排除第 19 层的方向光照不到方块，
	#   方块却照样在地上投出清晰的影子。）
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	parent.add_child(node)
	return node


func _process(delta: float) -> void:
	if _player == null or _camera == null:
		return
	# 场景拆除阶段相机可能已经出树，这时不该再做任何事
	if not _camera.is_inside_tree():
		return

	var control_ok := _player.is_control_enabled() and _player.is_mouse_captured()
	var has_bow := _inventory != null and _inventory.has_item(bow_item_id)

	_aiming = control_ok and has_bow and Input.is_action_pressed("aim")

	_update_fatigue(delta)

	if _drop_timer > 0.0:
		# 脱手之后弓还没搭起来，射不出箭。
		# 注意这里**不**继续蓄力：否则玩家按住不放会「边掉边蓄」，
		# 看起来像是弓自己又举起来了。
		if _charging:
			_charging = false
			_charge = 0.0
			EventBus.bow_charge_changed.emit(0.0)
	elif control_ok and has_bow and Input.is_action_pressed("fire"):
		_charge_up(delta)
	elif _charging:
		_release_and_fire()

	_update_view(has_bow, delta)
	_update_grab(delta)
	_update_pose(has_bow, delta)
	_sync_view_composite()


## 每帧同步子视口：尺寸、相机位姿、FOV、合成面片的大小。
##
## 四件事必须帧帧对齐，差一点都不行：
##   1) 子视口尺寸 = 主视口尺寸——否则子画面被拉伸；
##   2) 子相机位姿 = 主相机位姿——否则视角一动弓就跟着飘；
##   3) 子相机 FOV = 主相机 FOV——瞄准时 FOV 从 75 收到 55，
##      子相机不跟着收的话，弓在屏幕上的大小就和瞄准前不一样；
##   4) 合成面片尺寸 = 主相机视锥在 1 m 处的截面——
##      面片比视锥大一圈没关系（多出来的部分被画面外裁掉），
##      但**不能比视锥小**，否则弓的四角会被切掉。
func _sync_view_composite() -> void:
	if _view_viewport == null or _view_camera == null or _view_quad == null:
		return

	var vp_size := get_viewport().get_visible_rect().size
	if vp_size.x < 1.0 or vp_size.y < 1.0:
		return
	var vp_px := Vector2i(vp_size)
	if _view_viewport.size != vp_px:
		_view_viewport.size = vp_px

	_view_anchor.transform = _camera.global_transform
	_view_camera.fov = _camera.fov

	var distance := 1.0
	var height := 2.0 * distance * tan(deg_to_rad(_camera.fov) * 0.5)
	var width := height * (vp_size.x / vp_size.y)
	_view_quad.scale = Vector3(width * 0.5, height * 0.5, 1.0)


## 视图模型根节点（弓、弦、箭、双手、小臂都在它下面）。
##
## 视图模型现在活在**子视口自己的 World3D** 里，不再是主相机的直接子节点，
## 所以外部不能再靠 "相机/BowViewModel" 这种路径找它。
## 测试和调试都走这个方法。
func get_view_root() -> Node3D:
	return _view_root


## 切换视图模型显隐（第三人称关掉、回到第一人称再打开）。
func set_view_model_enabled(enabled: bool) -> void:
	_view_model_enabled = enabled
	if _view_root != null and not enabled:
		_view_root.visible = false


func is_view_model_enabled() -> bool:
	return _view_model_enabled


## 是否正在蓄力。第三人称用它把持弓手抬起来。
func is_charging() -> bool:
	return _charging


func _charge_up(delta: float) -> void:
	_charging = true
	# 重新扣扳机 = 搭一支新箭。
	# 上一支已经飞出去了，弦上必须是空的（否则弦上挂着一支
	# 没有箭尾对应的箭，看着像凭空多了一支）。
	_arrow_nocked = true
	# 拉弓的弦声：**起一次就一直在响**，音高跟着蓄力走。
	if not _draw_sound_started:
		_draw_sound_started = true
		Sfx.start_loop(BOW_DRAW_CHANNEL, &"bow_draw")
	# 体力不足时蓄力变慢，体力耗尽就完全蓄不满
	var stamina_ratio := 1.0
	if _player != null and _player.tuning.max_stamina > 0.0:
		stamina_ratio = clampf(_player.stamina / _player.tuning.max_stamina, 0.0, 1.0)

	var rate := 1.0 / maxf(max_charge_time, 0.01)
	if stamina_ratio <= 0.02:
		rate = 0.0
	elif stamina_ratio < 0.3:
		rate *= lerpf(0.35, 1.0, stamina_ratio / 0.3)

	_charge = clampf(_charge + rate * delta, 0.0, 1.0)

	# 弦声随蓄力升调：拉得越满，弦绷得越紧，声音越高。
	#
	# **它跟疲劳是同一个动作的两面**：弦声升到最高的那一刻，
	# 也是手臂最累的时候——玩家听得见自己快撑不住了。
	Sfx.set_loop_pitch(BOW_DRAW_CHANNEL, lerpf(0.8, 1.3, _charge))

	# **满蓄力后继续举弓，疲劳开始累积**：
	# 举得越久，手越抖，箭越飘，最后撑不住脱手。
	# 这一条把「一直瞄着不放」从最优解变成最差解。
	if _charge >= 1.0:
		_fatigue = clampf(_fatigue + delta / maxf(fatigue_hold_seconds, 0.01), 0.0, 1.0)
		if _fatigue >= 1.0:
			_drop()

	if _player != null and stamina_ratio > 0.0:
		_player.spend_stamina(stamina_per_second * delta)

	EventBus.bow_charge_changed.emit(_charge)


## 手臂撑不住：弓掉下来。
##
## 不消耗箭（这一箭根本没射出去），但玩家得重新搭箭——
## 代价是「时间」和「下一次射击的散布」，
## 不是「弹药」（箭矢本来就是无限的）。
func _drop() -> void:
	_charging = false
	_charge = 0.0
	_drop_timer = drop_recovery_seconds
	EventBus.bow_charge_changed.emit(0.0)
	_stop_draw_sound()
	# 弓掉到地上。**这是玩家必须听见的一下**——
	# 箭没射出去，光靠准星看不出来。
	Sfx.play(&"bow_drop")
	fire_failed.emit("fatigue")


## 停掉拉弓时的弦声。
func _stop_draw_sound() -> void:
	if not _draw_sound_started:
		return
	_draw_sound_started = false
	Sfx.stop_loop(BOW_DRAW_CHANNEL)


## 疲劳与连射手抖的每帧更新。
##
## - 满蓄力时疲劳累积（见 `_charge_up`）；
## - 松开后疲劳消退；
## - 连射计数只在时间窗内有效，超时就不算数了。
func _update_fatigue(delta: float) -> void:
	if _drop_timer > 0.0:
		_drop_timer = maxf(0.0, _drop_timer - delta)
	if _charge < 1.0 and not _charging:
		_fatigue = maxf(0.0, _fatigue - fatigue_recovery * delta)
	if _recent_shots > 0 and Time.get_ticks_msec() / 1000.0 - _last_shot_at > recent_shot_window:
		_recent_shots = 0


## 当前「稳不稳」：1 = 完全稳，0 = 最不稳。
##
## 准星用它来张开（看得见），发射方向也用它来算散布（算数）。
func get_stability() -> float:
	return clampf(1.0 - _fatigue - _shake_factor(), 0.0, 1.0)


## 这一箭实际会偏多少度。
func _spread_degrees() -> float:
	return _fatigue * fatigue_spread_deg + _shake_factor() * recent_shot_spread_deg


## 连射手抖的强度 0~1。
##
## 超过阈值的每一箭再加一点，上限是阈值再多 3 箭。
##
## 单独抽出来是因为**准星张开与实际散布必须用同一个数**：
## 两边各算一遍，早晚会算出不一样的结果，
## 那样准星张开的样子就变成了骗人的东西。
func _shake_factor() -> float:
	if _recent_shots <= recent_shot_threshold:
		return 0.0
	var over := float(_recent_shots - recent_shot_threshold)
	return clampf(over / 3.0, 0.0, 1.0)


func _release_and_fire() -> void:
	_charging = false
	var power := _charge
	_charge = 0.0
	EventBus.bow_charge_changed.emit(0.0)
	_stop_draw_sound()
	# 弦松手的声音。**误触（点一下就松手）也要有**——
	# 那一瞬间玩家听见的是「弦抖了一下」，不是「射了一箭」。
	Sfx.play(&"bow_release")

	# 手还要捏着弦一小会儿：弦得先弹回弓把，手指才能松开。
	#
	# 这一条放在「蓄力不足」的早退**之前**：
	# 哪怕是误触（点一下就松手），手也得先把弦放掉，
	# 不能僵在弦心上——弦心在弓把正上方，手僵在那儿正压着握弓手。
	_grab_hold = HAND_RELEASE_HOLD

	if power < min_charge_to_fire:
		return

	# 箭矢无限供应：不扣背包，也不检查数量
	# （docs/archery-and-realism.md §2）。
	# 体力才是唯一的消耗型资源——蓄力已经扣过了。

	spawn_arrow(power)
	# **记一次射击**：短时间内连射会让手越来越抖（`_spread_degrees`）。
	# 这是「无脑连射」唯一的代价——箭是无限的，抖是有限的。
	_recent_shots += 1
	_last_shot_at = Time.get_ticks_msec() / 1000.0
	_kick = maxf(_kick, 0.022)
	# 松弦：弓弦开始阻尼摆动（docs/archery-and-realism.md §P2-2）。
	# 真弦松手后会冲过静止位置再荡回来，抖两下才停。
	_string_wobble = STRING_WOBBLE_AMPLITUDE
	_string_wobble_phase = 0.0
	# 射出去的那支箭从视图模型里消失。
	_arrow_nocked = false
	fired.emit(power)


## 生成一支箭，返回生成的投射物（测试与调试用；没生成则返回 null）。
##
## 出膛点默认就是「搭在弦上那支箭的箭尾」：扣扳机时，弦上那支箭接着飞出去，
## 而不是从屏幕中央凭空刷出一支新的。目标比弦还近（贴脸、贴着墙）时退回
## 相机前方的枪口位置——否则箭会生在目标后面，从目标背后飞走。
##
## 暴露为公开方法，方便测试直接走真实发射路径。
func spawn_arrow(power: float) -> ArrowProjectile:
	if _camera == null or not _camera.is_inside_tree():
		return null
	var forward := -_camera.global_transform.basis.z
	# 兜底出膛点：比相机低 15 cm（持弓手的高度）、向前 0.6 m
	var muzzle := _camera.global_position + forward * 0.6 - _camera.global_transform.basis.y * 0.15

	# 出膛方向指向「准星真正打到的那个点」，而不是简单地和视线平行。
	# 出膛点在准星下方，速度若平行于视线，整支箭就会一直低一截：
	# 5 m 处正好从狼头上擦过去，玩家会觉得「准星明明压住了却没中」。
	# 从出膛点连线到命中点，近处自动补偿这个落差，远处仍然要自己抬枪补弹道。
	var aim_point := _crosshair_point()
	var aim_distance := _camera.global_position.distance_to(aim_point)

	var spawn := muzzle
	if _nocked_arrow != null and _nocked_arrow.is_inside_tree():
		var nock := _nocked_arrow.global_position
		# 目标必须明显在弦前面，箭才从弦上发
		if aim_distance > _camera.global_position.distance_to(nock) + 0.25:
			spawn = nock

	var direction := (aim_point - spawn).normalized()
	if direction.dot(forward) < 0.2:
		direction = forward

	# **疲劳与手抖真的会打偏**（docs/archery-and-realism.md §4 P0-1）。
	#
	# 散布是绕视线轴的一个随机偏移，落在相机平面上：
	# 准星的开合与这个散布用的是**同一个稳定度数值**——
	# 玩家看见的「手不稳」和箭实际飞偏的方向是同一件事。
	# 静止、充分瞄准、隔几秒再射 → 散布为 0，箭精确命中准星中心。
	# 满蓄力死举或连射之后 → 箭会飘。
	#
	# **这不是随机噪声**：散布为 0 时偏移严格为 0，
	# 所以「手稳」永远是准的，不存在"明明瞄对了却随机偏了"。
	direction = _apply_spread(direction)

	var arrow := ArrowProjectile.new()
	arrow.name = "Arrow"
	arrow.damage = damage
	arrow.hit.connect(_on_arrow_hit)
	arrow.launch(direction, power)

	# 必须先入树再设 global_position：节点不在场景树里时 Godot 会忽略
	# 这个赋值，箭会落在父节点原点上（也就是世界原点），而不是射手手里。
	var parent := _player.get_parent()
	if parent == null:
		parent = get_tree().current_scene
	parent.add_child(arrow)
	# 往前让 6 cm，避免和还挂在弦上的那支箭共面闪烁
	arrow.global_position = spawn + direction * 0.06
	# 入树后立刻摆正朝向，否则第一帧的箭是横着的
	arrow.face(direction)

	# 弓响会暴露位置
	_player.notify_noise(1.2)
	return arrow


## 把散布加到发射方向上。
##
## 散布是绕视线轴的随机偏移，落在相机平面上。
## 准星的开合与它用的是同一个稳定度数值（见 `get_stability`），
## 所以玩家看得见的手抖和箭实际飞出去的方向是同一件事。
##
## **散布为 0 时偏移严格为 0**：手稳的时候箭精确命中准星中心，
## 不存在「明明瞄对了却随机偏了」这种事。
func _apply_spread(direction: Vector3) -> Vector3:
	var degrees := _spread_degrees()
	if degrees <= 0.001:
		return direction
	if _camera == null or not _camera.is_inside_tree():
		return direction
	var basis := _camera.global_transform.basis
	var right := basis.x.normalized()
	var up := basis.y.normalized()
	var angle := randf() * TAU
	# tan(散布角) ≈ 偏移量 / 距离，这里取单位距离上的偏移。
	var offset := (right * cos(angle) + up * sin(angle)) * tan(deg_to_rad(degrees))
	return (direction + offset).normalized()


## 准星指向的世界坐标：从相机沿视线打一条射线，取第一个命中点。
##
## 没打到东西就返回 200 m 外的远点——那支箭的初速方向几乎等同于视线，
## 弹道下坠仍然要玩家自己估。
func _crosshair_point() -> Vector3:
	var forward := -_camera.global_transform.basis.z
	var from := _camera.global_position
	var to := from + forward * 200.0
	var space := get_world_3d().direct_space_state
	var query := PhysicsRayQueryParameters3D.create(from, to)
	# 世界层 + 敌人层 + 树，和箭矢的射线完全一致。
	#
	# **树这一层必须一起带上**：箭的掩码里有树，准星却没有的话，
	# 瞄着树干时准星会指到树后面去，箭却钉在树上——
	# 「准星指哪，箭就打哪」这条最基本的对应关系就断了。
	# 玩家自己不在这些层上，不会挡住射线。
	query.collision_mask = 1 | 8 | 16
	query.collide_with_areas = false
	var result := space.intersect_ray(query)
	if result.is_empty():
		return to
	return result["position"]


func _on_arrow_hit(_target: Node, _damage: float, weakpoint: bool) -> void:
	EventBus.hit_confirmed.emit(weakpoint)


## 更新弓的抬放。
##
## 手里有弓就一直拿着（垂在画面右下），瞄准或蓄力时抬到画面左侧三分之一，
## 把屏幕中央让给准星。
##
## 过渡是**显式的时长 + 缓动曲线**，不是「每帧朝目标 lerp 一点」：
## 后者是指数逼近，看起来像弓自己在滑，不像是被举起来的。
## 现在举起 0.30 s、放下 0.42 s，两头速度都为 0，
## 于是弓是被「送到位」的，不是弹到位的。
func _update_view(has_bow: bool, delta: float) -> void:
	if _view_root == null:
		return
	_view_root.visible = has_bow and _view_model_enabled
	if not has_bow:
		_bob_weight = 0.0
		return

	# **脱手期间弓是放下的**：手臂撑不住，弓掉下去，玩家得重新把它举起来。
	# 这段时间里也射不出箭。
	# 不做这个视觉，玩家只会看到「按了没反应」，根本不知道发生了什么。
	var dropped := _drop_timer > 0.0
	var raised := (_aiming or _charging) and not dropped
	_raise_target = 1.0 if raised else 0.0
	# 放下比举起慢：举起是手臂用力推，收弓是重力把弓带回去。
	var duration := RAISE_TIME if _raise_target > _raise else LOWER_TIME
	_raise = move_toward(_raise, _raise_target, delta / duration)
	# 缓动曲线：smoothstep，两端速度为 0、中间最快。
	var eased := _ease_curve(_raise)

	# 弓的位置：垂弓位与举弓位之间插值。
	# 举弓位不是手填的，是「箭尖落在准星」反解出来的（见 _aim_offset），
	# 所以偏航角只管弓臂轮廓，两个要求不再抢同一个旋钮。
	_bow_pivot.position = view_offset.lerp(_aim_offset(), eased)
	_bow_pivot.rotation_degrees = view_rotation_degrees.lerp(aim_view_rotation_degrees, eased)

	# 瞄准时收窄视野。脱手期间不算瞄准：弓已经放下了，
	# 视野应该回到正常，不然玩家会觉得「弓举着但就是不让射」。
	#
	# **举着望远镜的时候让位**：弓与望远镜都写这同一个相机的视野，
	# 两个写者同时写，画面会一帧一个焦距地抖。
	# 互斥由玩家那边保证（举弓时望远镜不响应）。
	if _player != null and _player.is_observing():
		return

	var aiming_now := _aiming and not dropped
	var target_fov := _base_fov
	if aiming_now:
		target_fov = aim_fov
	_camera.fov = lerpf(_camera.fov, target_fov, 0.25)

	if _player != null:
		_player.look_sensitivity_scale = aim_sensitivity_scale if aiming_now else 1.0


## 举弓/收弓的缓动曲线（smoothstep）。
##
## 两端速度为 0、中间最快：弓离开手时是慢慢加速的，
## 到位前又开始减速，于是有一个「送到位」的手感。
static func _ease_curve(t: float) -> float:
	var c := clampf(t, 0.0, 1.0)
	return c * c * (3.0 - 2.0 * c)


## 拉弦手握弦程度的过渡。
##
## 手捏着弦（_grab = 1）还是已经松开（_grab = 0），
## 要和「弦被拉了多少」分开算：
##
##   - 弓举起来但没扣扳机：弦没拉，手也不必捏着弦 → 松开
##   - 扣住扳机蓄力：手捏着弦，跟着弦心一起往后走 → 捏着
##   - 松手：弦先弹回弓把（这期间手还捏着），
##     然后手松开、撤回到弓把下方 → 松开
##
## 之前手的位置只由 `_raise` 决定，手永远钉在弦心上；
## 松手之后弦心正好塌回弓把上方，于是拉弦手压住了握弓手，
## 袖子还竖在画面正中当一条黑柱。
func _update_grab(delta: float) -> void:
	if _grab_hold > 0.0:
		_grab_hold -= delta
		_grab_target = 1.0
	else:
		_grab_target = 1.0 if _charging else 0.0
	var duration := HAND_GRAB_TIME if _grab_target > _grab_phase else HAND_RETURN_TIME
	_grab_phase = move_toward(_grab_phase, _grab_target, delta / duration)
	_grab = _ease_curve(_grab_phase)


## 举弓时弓在画面上的位置：**由「箭尖落在准星」反解**。
##
## 要落在准星上的不是弓上某个点，而是**箭尖**。
## 箭尖的位置是两段拼出来的：
##
##   箭尖 = 弓的平移 + 弓的基 × 弦心 + 射击方向 × 箭长
##
## 三个量都要算进去，缺一个箭尖就偏一截。
##
## **最容易漏的是箭长那一段。**
## 弓挂在带 scale 的枢轴下面（view_scale = 0.9），
## 而箭节点挂在**视图模型根**上（不缩放）——
## 节点路径必须保持在 BowViewModel/NockedArrow，
## 箭就不能挪到枢轴下面去继承缩放。
## 于是箭的 0.5145 m 是**真实长度**，不能拿缩放后的基去量它。
##
## 之前把「弦心 - 箭长」一起塞进缩放后的基里算，
## 差出来的是 (1/0.9 - 1) × 0.5145 ≈ 5.7 cm 的一小段，
## 箭尖因此恒定偏出准星 36 px（实测）。
##
## 偏航角现在只管弓臂的轮廓，箭在准星由这里的几何保证。
func _aim_offset() -> Vector3:
	var basis := Basis.from_euler(Vector3(
		deg_to_rad(aim_view_rotation_degrees.x),
		deg_to_rad(aim_view_rotation_degrees.y),
		deg_to_rad(aim_view_rotation_degrees.z)
	)).scaled(Vector3.ONE * view_scale)
	# 弦心在弓本地坐标里的位置（满蓄力）。
	var nock := NOCK_REST + Vector3(0.0, 0.0, MAX_DRAW)
	# 弦心经弓的基转过去之后，在视图模型根坐标系里的位置。
	var p := basis * nock
	# 箭从弦心沿射击方向伸出去的那一段（未缩放的真实长度）。
	var s := (basis * Vector3(0.0, 0.0, -1.0)).normalized() * ARROW_LENGTH
	# 把 x / y 抵消掉，箭尖就正好落在相机视线上（准星）。
	return Vector3(-(p.x + s.x), -(p.y + s.y), aim_view_depth)


## 每帧摆放双手、弓弦与箭，并叠加持弓的摆动。
func _update_pose(has_bow: bool, delta: float) -> void:
	_update_bob(delta)
	if not has_bow or _view_root == null:
		return

	# 拉弦量：蓄力时跟着 charge 走，松手/收弓时回弹
	var draw_target := _charge * MAX_DRAW if (_aiming or _charging) else 0.0
	_draw = lerpf(_draw, draw_target, minf(1.0, 18.0 * delta))

	# 弓臂受力弯曲：满弦时弓梢朝目标方向挪一点。
	# 弦的两端接在弓梢上，所以弯曲之后弦必须跟着重算，
	# 否则弦会从弓梢上脱开一截。
	_update_limb_flex(_draw / MAX_DRAW)

	# 松弦后的弦抖动（§P2-2）：衰减正弦。
	if _string_wobble > 0.0005:
		_string_wobble_phase += delta * STRING_WOBBLE_HZ * TAU
		_string_wobble *= exp(-STRING_WOBBLE_DAMPING * delta)
	else:
		_string_wobble = 0.0
		_string_wobble_phase = 0.0
	var wobble := Vector3(0.0, 0.0, _string_wobble * sin(_string_wobble_phase))

	# 双手与弓同一个父节点，用弓的本地坐标摆位即可
	var nock_local := NOCK_REST + Vector3(0.0, 0.0, _draw)

	# 弓弦：两段折线，从上下弓梢连到弦心；拉弦时折成 V 形
	#
	# 弦的末端要多伸进弦心一点（0.03 m）：
	# 弦心就是右手拳心，弦正好停在拳心时，
	# 断口会从手背里戳出一个白管子头。
	var tip_up := _limb_tip(_bow_limb_upper, PropKit.bow_limb_tip_upper())
	var tip_low := _limb_tip(_bow_limb_lower, PropKit.bow_limb_tip_lower())
	var string_nock := nock_local + wobble
	var string_end := string_nock + (string_nock - tip_up).normalized() * 0.03
	_string_top.transform = _segment_transform(tip_up, string_end, 0.0038)
	_string_bottom.transform = _segment_transform(tip_low, string_end, 0.0038)

	# 左手扣住弓把：四指绕着竖直的弓把卷一圈，
	# 小臂朝镜头背后伸（手臂本来就在镜头后面，藏起来最干净）
	var left_basis := _hand_basis(BOW_HAND_ROD, BOW_HAND_WRIST, BOW_HAND_ROLL)
	_left_hand.transform = Transform3D(left_basis, GRIP_POINT)
	_left_arm.transform = Transform3D(
		_arm_basis(_to_bow_dir(BOW_HAND_ARM), left_basis),
		GRIP_POINT + left_basis * WRIST_OFFSET
	)

	# 右手：捏着弦时在弦心，松开后撤回到弓把下方。
	# 一直僵在握把边上，两只手会挤在一起，像一块看不出形状的疙瘩。
	#
	# 手必须真的搭在弦上：手的原点就是「被握的杆的轴心」，
	# 把原点放在弦心上，弦才会从指弯里穿过去，
	# 而不是悬在手边像贴上去的。
	#
	# 垂弓时右手挂在弓把正下方 15 cm：
	# 之前垂 24 cm 还往外挪 10 cm，屏幕上离弓把空了将近 200 px，
	# 读起来像一只跟弓没关系的手飘在旁边。
	#
	# 弦的抖动也加在手上：弦是勾在手指上的，
	# 弦抖而手不抖，看起来就像弦从手指里滑出去了。
	#
	# **手的落点由「握弦程度」决定，不是由「弓有没有举起来」决定。**
	# 弦心在弓把正上方 9.5 cm，弦心一塌回来（松手），
	# 手就正好压在握弓手身上，袖子还竖在画面正中当一条黑柱。
	# 所以松手之后手要主动撤回到弓把下方。
	var apex := nock_local + wobble
	var rest_hand := GRIP_POINT + Vector3(0.03, -0.15, 0.04)
	var string_hand_pos := apex.lerp(rest_hand, 1.0 - _grab)
	var right_basis := _hand_basis(
		STRING_HAND_ROD, STRING_HAND_WRIST, STRING_HAND_ROLL, STRING_HAND_WRIST_ANGLE
	)
	_right_hand.transform = Transform3D(right_basis, string_hand_pos)
	_right_arm.transform = Transform3D(
		_arm_basis(_to_bow_dir(STRING_HAND_ARM), right_basis),
		string_hand_pos + right_basis * WRIST_OFFSET
	)

	_update_arrow(nock_local + wobble)


## 弓臂受力弯曲（docs/archery-and-realism.md §P2-2）。
##
## 低多边形做不出真正的弯曲，只能让弓臂绕**肩**转一个小角度：
## 弓梢因此朝目标方向挪十来毫米，两支弓臂的梢都朝前，
## 整把弓于是被「拉」浅了一点。
##
## 上下两个方向相反（上弓臂 -flex、下弓臂 +flex），
## 因为两根弓臂在弓的本地坐标里是上下镜像的。
func _update_limb_flex(ratio: float) -> void:
	var flex := LIMB_FLEX_DEGREES * clampf(ratio, 0.0, 1.0)
	if _bow_limb_upper != null:
		_bow_limb_upper.rotation_degrees = Vector3(-flex, 0.0, 0.0)
	if _bow_limb_lower != null:
		_bow_limb_lower.rotation_degrees = Vector3(flex, 0.0, 0.0)


## 弓梢在弓本地坐标里的**当前**位置（弓臂转过之后）。
##
## 弓臂节点的网格外原点在肩上，所以弓梢要先减去肩、
## 转到弓臂自己的基里、再转回弓的本地坐标。
static func _limb_tip(node: MeshInstance3D, rest_tip: Vector3) -> Vector3:
	if node == null:
		return rest_tip
	return node.position + node.basis * (rest_tip - node.position)


## 箭的摆放：箭尾钉在弦心，方向就是弓的射击轴。
##
## 箭必须与弓臂、弓弦自洽：弓臂弧线和弓弦折线都在弓的 **YZ 平面**上，
## 箭沿本地 -Z 射出，所以箭的方向就是弓的 -Z 轴——
## 箭于是真的躺在弓臂平面里横跨弓弦，而不是从弓侧面横穿出来。
##
## 之前箭的方向是相机空间的常量（0.33, 0.09, -0.94），
## 与弓弦不在一条轴线上：屏幕上就是一支从画面左下斜穿到右上的棍子，
## 箭尖也永远够不到准星。
func _update_arrow(nock_local: Vector3) -> void:
	if _nocked_arrow == null:
		return
	# 箭射出去了就要从弦上消失：
	# 留着的话屏幕上是一支凭空往前滑的箭，箭尖还会离开准星一大截。
	_nocked_arrow.visible = _arrow_nocked
	var nock_view := _bow_pivot.transform * nock_local
	var shoot_dir := (_bow_pivot.transform.basis * Vector3(0.0, 0.0, -1.0)).normalized()
	_nocked_arrow.transform = Transform3D(Basis.looking_at(shoot_dir, Vector3.UP), nock_view)


## 手的朝向：X = 被握杆的轴向，Z = 手腕方向，Y = Z × X。
##
## 手模的网格就按这个约定造（见 PropKit.make_player_hand）：
## 杆从原点穿过，手指绕着原点卷，手背与手腕在 +Z。
##
## roll_degrees 让手能绕着杆自转：
## 握弓手自转 22°（指节稍稍转向镜头），拉弦手自转 52°（看到勾弦的手指）。
##
## wrist_degrees 是另一个自由度：绕**手腕方向**（手局部 Z）转，
## 也就是「手腕的角度」——手在杆上的倾斜程度。
## 它和 roll 是两回事：roll 绕着杆转（换哪一侧朝上），
## wrist 绕着手腕转（改变杆轴相对于视线的关系）。
##
## 为什么拉弦手必须给它一个角度：
## 手指卷成的那道弧垂直于手局部 X（杆轴）。
## 拉弦手的杆轴 = 弦的方向，而弦是朝射手拉回来的，
## 于是杆轴几乎和视线平行 → 那道弧正对相机，
## 四根手指被完全摊开成一把梳子（实测过，屏幕上就是五条并排的长条）。
## 转 30° 之后杆轴与视线接近垂直，弧几乎侧对相机，
## 四根手指缩成并排的四个指节凸起——那才是「手在捏弦」的侧影。
## 真实射手拉弦时手本来就是斜着的，不是正对着弦。
static func _hand_basis(rod_axis: Vector3, wrist_dir: Vector3, roll_degrees: float = 0.0,
		wrist_degrees: float = 0.0) -> Basis:
	var x := rod_axis.normalized()
	var z := wrist_dir.normalized()
	# 手腕方向不会和杆轴完全正交（手要绕过杆，腕又斜着来），
	# 先把杆轴上的分量去掉，剩下的才是真正的手腕朝向
	z = z - x * z.dot(x)
	if z.length_squared() < 0.0001:
		z = Vector3.UP.cross(x)
		if z.length_squared() < 0.0001:
			z = Vector3.RIGHT
	z = z.normalized()
	var y := z.cross(x).normalized()
	if not is_zero_approx(roll_degrees):
		var roll := Basis(Vector3(1.0, 0.0, 0.0), deg_to_rad(roll_degrees))
		x = roll * x
		y = roll * y
		z = roll * z
	if not is_zero_approx(wrist_degrees):
		# 只转 X/Y，Z（手腕朝向）保持不变：
		# 这是手腕在转，不是整条胳膊在转。
		var tilt := Basis(Vector3(0.0, 0.0, 1.0), deg_to_rad(wrist_degrees))
		x = tilt * x
		y = tilt * y
	return Basis(x, y, z)


## 小臂的朝向：+Z 对准手臂方向，绕长轴的转角参考手的基。
##
## 小臂要单独给一套基：手得同时对齐「杆轴」和「手腕方向」两件事，
## 而这两者并不正交，小臂跟着手的基走就会被拧到画面中央横扫。
## 肘部本来就可以比手腕多弯一点，所以小臂方向可以独立给。
static func _arm_basis(direction: Vector3, hand_basis: Basis) -> Basis:
	var z := direction.normalized()
	var x := hand_basis.x - z * hand_basis.x.dot(z)
	if x.length_squared() < 0.0001:
		x = Vector3.UP.cross(z)
		if x.length_squared() < 0.0001:
			x = Vector3.RIGHT
	x = x.normalized()
	var y := z.cross(x).normalized()
	return Basis(x, y, z)


## 把相机空间的方向换算成弓的本地方向。
##
## 小臂的方向是按「屏幕上往哪儿走」定的（见 BOW_HAND_ARM），
## 但手挂在弓身上，所以摆位时还得换算回弓的本地坐标。
func _to_bow_dir(camera_dir: Vector3) -> Vector3:
	if _bow_pivot == null:
		return camera_dir
	return (_bow_pivot.transform.basis.inverse() * camera_dir).normalized()


## 持弓的摆动：走路上下颠、左右晃，站定呼吸，转视角有惯性滞后。
func _update_bob(delta: float) -> void:
	if _player == null or _view_root == null:
		return

	var speed := Vector2(_player.velocity.x, _player.velocity.z).length()
	var grounded := _player.is_on_floor()
	var walk := clampf(speed / maxf(_player.tuning.walk_speed, 0.01), 0.0, 1.6)
	var target_weight := walk if grounded else 0.2
	_bob_weight = lerpf(_bob_weight, target_weight, minf(1.0, 6.0 * delta))
	_bob_time += delta * TAU * (0.85 + speed * 0.14)

	# 转视角时的滞后：镜头转得快，手里的弓慢半拍
	var yaw := _player.rotation.y
	var pitch := _head.rotation.x if _head != null else 0.0
	var yaw_delta := rad_to_deg(wrapf(yaw - _prev_yaw, -PI, PI))
	var pitch_delta := rad_to_deg(pitch - _prev_pitch)
	_prev_yaw = yaw
	_prev_pitch = pitch
	var lag := Vector2(
		clampf(-yaw_delta * 0.5, -SWAY_ROTATION_DEGREES, SWAY_ROTATION_DEGREES),
		clampf(-pitch_delta * 0.45, -SWAY_ROTATION_DEGREES, SWAY_ROTATION_DEGREES)
	)
	_sway = _sway.lerp(lag, minf(1.0, 10.0 * delta))

	# 落地时补一记下沉，射箭时也有一点点后坐
	if grounded and not _was_grounded:
		_kick = maxf(_kick, 0.03)
	_was_grounded = grounded
	_kick = lerpf(_kick, 0.0, minf(1.0, 9.0 * delta))

	var breathe := sin(Time.get_ticks_msec() * 0.0016) * 0.0012 * (1.0 - clampf(walk, 0.0, 1.0))
	var side := sin(_bob_time) * BOB_SIDE * _bob_weight
	var up := sin(_bob_time * 2.0) * BOB_UP * _bob_weight + breathe - _kick
	var roll := sin(_bob_time) * BOB_ROLL_DEGREES * _bob_weight

	_view_root.position = Vector3(side, up, 0.0)
	_view_root.rotation_degrees = Vector3(_sway.y, _sway.x, roll)


## 把一段沿 +Y 的方柱摆到 from → to，粗细为 thickness（与起点同一坐标空间）。
static func _segment_transform(from: Vector3, to: Vector3, thickness: float) -> Transform3D:
	var delta := to - from
	var length := delta.length()
	if length < 0.0001:
		return Transform3D(Basis.IDENTITY.scaled(Vector3.ONE * thickness), from)
	var y := delta / length
	var reference := Vector3.UP if absf(y.dot(Vector3.UP)) < 0.98 else Vector3.RIGHT
	var x := reference.cross(y).normalized()
	var z := x.cross(y)
	return Transform3D(Basis(x * thickness, y * length, z * thickness), from)


## 当前蓄力比例，供 HUD 显示。
func get_charge() -> float:
	return _charge


## 当前举弓程度（0 = 垂弓，1 = 完全举弓）。
## 供测试等待举弓动作做完用——举弓有明确时长，按帧等会等不准。
func get_raise() -> float:
	return _raise


func is_aiming() -> bool:
	# 脱手期间弓已经放下了，不算瞄准。
	return _aiming and _drop_timer <= 0.0


## 弓是不是脱手了（手臂撑不住，正在重新搭箭）。
func is_dropped() -> bool:
	return _drop_timer > 0.0


## 当前的散布角度（度）。0 = 完全准。
## 供测试断言「疲劳确实让箭变飘」用。
func get_spread_degrees() -> float:
	return _spread_degrees()


## 供测试用：强行把疲劳设到某个值（0~1）。
func set_fatigue(value: float) -> void:
	_fatigue = clampf(value, 0.0, 1.0)


## 供测试用：设置「刚射了几箭」，用于验证连射手抖。
func set_recent_shots(count: int) -> void:
	_recent_shots = maxi(count, 0)
	_last_shot_at = Time.get_ticks_msec() / 1000.0
