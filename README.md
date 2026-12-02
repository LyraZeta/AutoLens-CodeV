# AutoLens 0.4 — 光学初始结构自动搜索

AutoLens 运行于 Windows PowerShell 5.1 和 .NET Framework。命令行 `Standalone` 可以独立追迹并优化可见光球面镜头，`Inspect` 可以离线检查请求与静态处方。原生 `Search` 和 GUI 发起的搜索需要安装 CODE V 2026 并具备可用许可证。默认安装目录为 `C:\CODEV2026`，可通过请求中的 `search.codev_home` 修改。

原生搜索将设计指标转换为可执行的搜索任务，组合**本机已有处方、原创球面结构生成、多起点 CODE V 局部优化和独立复核**，输出原生 LEN/SEQ、逐项约束结果、共同像面 MTF 和比较报告。完整 JSON 的隐藏指标会保留，不必逐个填入窗口。

**搜索结束不等于找到合格结构。** 默认预算用于先探索起点与约束缺口，增加预算也不保证存在或找到满足所有指标的解。0.4 分开报告“结构可用”和“光学验收通过”：只有结构门禁通过且保存了对应处方，才进入可用初始结构列表；失败或缺证据的处方只供诊断，评分最低也不会成为推荐。

工程可直接使用 Windows PowerShell 5.1 和 .NET Framework，无需安装 Python 或 GPU 工具链。实现见 [入口](AutoLens.ps1)、[请求模型](request.ps1)、[独立球面追迹器](standalone_tracer.cs)、[独立优化流程](standalone.ps1)、[原生搜索](search.ps1)、[生成器](synthesis.ps1)、[原生评价](metrics.ps1) 和 [报告](report.ps1)。

## 从 GitHub 获取并运行

本仓库保存 AutoLens 0.4 的独立几何光学后端与 CODE V 原生后端，支持焦距/F 数/入瞳直径联动、像面与视场联动，以及可选最小镜片数约束。

1. 将仓库克隆或下载到任意可写目录，保持文件的相对位置。
2. 要先跑独立三片镜头示例，从项目根目录按第 2 节的 `-Mode Standalone` 命令启动。
3. 使用原生搜索时，确认本机可创建已获许可的 `CodeV.Application` COM 对象。双击 `Start.cmd` 后导入根目录或 `examples` 中的请求。若 CODE V 安装位置不同，在界面或 v2 JSON 的 `search.codev_home` 中设置本机路径。程序、商业玻璃库或专利库由本机 CODE V 安装提供。
4. 最近一次 GUI 请求写入根目录 `spec.json`；搜索结果写入 `runs`。这两者及 `.runtime` 中的缓存、验证记录和备份均不纳入版本管理。

| 示例 | 用途 |
| --- | --- |
| `examples/standalone_triplet.json` | 独立模式默认请求，50 mm、F/10、半视场 5° 的可见光三片球面镜头 |
| `YutongCup2026_Problem2.json` | 2026 宇瞳杯赛题二原始指标与 8 mm 试算目标；赛题要求为尽量增大焦距 |
| `examples/YutongCup2026_Problem2_14mm.json` | 当前 14 mm、F/1.8、φ7.8 mm 像面请求；EPD 7.7778 mm，半视场 15.5663°，最大片数 12，最小片数留空 |
| `MWIR7_requirements.json` | 完整 MWIR7 指标示例；其中 `C:\CVUSER\...` 是原开发环境的来源记录，相关私有设计文件不随仓库分发 |

14 mm 示例保存的是**设计请求**，不是已经优化并通过赛题验收的镜头。原机的外部种子、商业结构库和运行结果不在仓库内；可用候选与实际优化结果取决于本机资源和搜索预算。

在仓库根目录运行现有的请求/约束回归：

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\tests\aperture_linkage_tests.ps1
```

该回归包含 35 个用例，不启动 CODE V；输出为 `tests/aperture_linkage_results.json`。它验证参数联动、最小片数与结构门禁，不替代真实光学验收。

命令行预检和运行目录保护也可以在没有 CODE V 的机器上验证。以下两项测试使用临时目录。

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\tests\inspect_tests.ps1
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\tests\run_directory_tests.ps1
```

搜索调度与结果选型另有三组离线回归。

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\tests\multistart_tests.ps1
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\tests\refinement_portfolio_tests.ps1
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\tests\verified_tradeoff_tests.ps1
```

独立光学后端可单独运行回归测试。

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\tests\standalone_tests.ps1
```

下文保留原项目的完整使用说明与历史验证记录。出现的 `C:\Document\Indescribable\AutoLens`、`runs/...`、`.runtime/...` 等路径是开发时的示例或本地证据位置；在其他设备运行时换成本机路径，历史验证文件无需复制。

## 1. 从窗口开始

1. 双击项目目录中的 **Start.cmd**。启动器仅给当前 PowerShell 进程指定 `RemoteSigned`，不修改系统执行策略。
2. 点击 **导入 JSON…**，选择 `MWIR7_requirements.json`、旧版平坦 `spec.json`，或以前运行保存的 v2 请求。也可点击“可见光演示”或“中波红外示例”建立独立演示任务。
3. 核对任务名称、带正负号的焦距、F 数、半视场、波长和搜索预算。可选填 **最小镜片数**，留空表示不设额外下限；填写后应不大于最大片数。点击 **导入说明**，查看完整原文、字段映射与假设。完整项目中没有在表单展开的视场、MTF、冷光阑、机械和材料要求仍随本轮请求执行或诊断。
4. 选择 **构型** 与 **实体孔径光阑位置**，核对只读策略摘要；可保留“自动”。按需要添加结构目录。高级搜索设置和完整结构限制保留在导入 JSON 中。
5. 点击 **开始查找初始结构**。程序校验参数，保存完整 v2 请求，启动后台搜索。导入动作本身不计算、不写配置文件。
6. 通过 **查看结果报告** 或 **打开结果目录**查看当前或最近一轮结果。窗口分别显示已优化、已复核、结构可用、结构不可用和光学验收通过的数量。

“最小镜片数”“最大总长”“最小像面间隙”“最大 RMS 波前”可以留空，表示没有单独给出这些上限或下限。镜片数上下限均为 1 至 30 的整数，同按实际玻璃元件/材料段计数；胶合件的各玻璃片分别计数，保护片也计入。最小片数用于结构生成、结构库筛选及实际处方的硬验收；少于下限的候选不会作为可用初始结构导出。留空不会删除文件内定义不同的约束，例如最后折射面至像面的距离范围，也不会取消 MTF 要求。必需参数缺失、错误类型、非法范围或相互矛盾的数据会拒绝开始；导入失败时原表单保持不变。

点击 **停止后续计算**会写入本轮 `cancel.request`。引擎在允许停止的步骤和异步优化等待中响应，保存已获得记录并关闭自己创建的 CODE V 会话。关闭 GUI 时若仍在计算，会明确提示后台继续运行。已有 CODE V 会话不作为搜索会话使用。

### 导入后的保存与联动

- 支持三种输入：旧版平坦 `schema_version: 1`、`document_type: "optical_design_requirements"` 的完整指标、以及 `schema_version: 2` 的运行请求。
- GUI 为每次启动创建带时间戳和随机后缀的独立目录，并在其中保存 `effective_request.json`。根目录 `spec.json` 保存最近一次完整写入的 GUI 请求，供下次恢复。引擎另写 `normalized_request.json`，记录实际规范参数、完整指标、来源和假设。
- 导入源文件保留；如果导入的就是根目录 `spec.json`，点击开始时会按“最近请求”的用途更新它。长期维护的原始指标应单独命名，例如 `MWIR7_requirements.json`。
- 表单中的焦距和 F 数是本轮目标。修改任一项后，名义入瞳直径始终按 `EPD=|EFL|/F` 推导，并在窗口中显示。例如 8 mm、F/1.8 改为 14 mm、F/1.8 时，EPD 从 4.4444 mm 更新为 7.7778 mm。派生覆盖写入请求记录，不再沿用旧 EPD 改写用户的 F 数。JSON 同时给出三者且相互矛盾时会明确报错；可省略 EPD 让程序推导。
- 导入文件指定了与原设计场一致的 `detector.design_image_circle_diameter_mm` 时，默认保持像面尺寸和各场点理想像高；修改焦距后逐点按 `atan(h/|EFL|)` 更新角度，窗口中的半视场同步显示。φ7.8 mm 像面在 14 mm 焦距下的半角为 15.5663178°。主动修改半视场会切换到手动角度输入，重新导入可恢复像面联动。未指定上述像面绑定的通用任务保持角度输入；不会用探测器中央有效区覆盖完整设计场。已有探测器宽、高、对角线派生视场随焦距同步换算。
- 修改手动半视场时，原场角按新旧半角比例缩放并保留对应权重。最小片数在完整 JSON 中使用 `requirements.system.min_lens_elements`，旧版平坦 JSON 使用 `min_elements`，不填写或 `null` 均表示不设下限；最大值分别使用 `max_lens_elements` / `max_elements`。
- 选择演示预设会切换为新的基础任务，不继承此前导入的隐藏要求。中波红外预设为 4300/3500/2700 nm；它不是完整 MWIR7 项目。

## 2. 命令行 Standalone、Search 与 Inspect

### Standalone 独立追迹与优化

从项目根目录执行以下命令即可运行内置 BK7/F2/BK7 三片镜头。默认读取 `examples/standalone_triplet.json`，结果写入新建的 `runs/standalone_时间戳/`。

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\AutoLens.ps1 -Mode Standalone
```

用 `-Config` 指定其他设计请求，用 `-OutDir` 指定新的或已有的空目录。波长须在 380–780 nm 内，系统为物方无穷远、正焦距、平面实像的同轴球面折射系统。支持空气、BK7 和 F2。在 v2 请求的 `search.seed_files` 中可以列出一份或多份静态 `.seq` 球面起点，路径相对该请求文件解析。未指定起点时，程序按目标焦距缩放内置三片镜头。标记为 `STO` 的表面须有 `CIR` 圆形通光半径，其他表面省略 `CIR` 时按未指定机械限光边界处理。

程序按波长计算折射率，用等面积入瞳采样光线逐面折射，在各场共用的像面上计算多色 RMS 斑点半径。优化逐个调整有光焦度表面的曲率，用末个有光焦度的表面补偿参考波长焦距，再调整共同像面。最终用更密的采样重测起点和试算结果，每一场、每一波长的通过数均须至少达到基线。优先满足已给定的轴向总长和像面间距边界，在满足这些边界的处方之间，按全场加权 RMS 光斑半径与焦距绝对误差之和择优。没有满足边界的可用处方时，命令返回具体原因。

成功运行会写出以下两个文件。

- `standalone.seq` 保存选中的球面半径、厚度、材料、光阑和共同像面位置。
- `results.json` 记录各起点、选中处方的 `baseline` 和 `optimized`、各场 RMS 半径及每个波长的发射数与通过数。状态 `preliminary` 表示名义几何光学初算。实体光阑边缘、波前、衍射 MTF、温度变化及公差仍待验证。

2026 年 12 月 2 日的默认示例使用 656.3、546.1、486.1 nm 三个波长，谱权重为 1、2、1，视场为 0°、3.5°、5°。下表使用同一组加密采样，便于直接比较起点与优化结果。[本机运行记录](runs/standalone_20261202_190736_029/results.json)

| 实测量 | 起点 | 优化后 |
| --- | ---: | ---: |
| 参考波长近轴 EFL / mm | 50.000 | 50.000 |
| 全场加权 RMS 斑点半径 / µm | 17.611 | 10.834 |
| 最差场 RMS 斑点半径 / µm | 25.273 | 13.411 |
| 首面顶点至共同像面的轴向距离 / mm | 59.947 | 61.496 |

该示例在每场每波长采样 8 环 × 48 方位，优化前后各组均通过 384/384 条。5° 边场的斑点缩小，轴上 RMS 半径由 7.429 µm 增至 10.426 µm。通过比例仅描述本轮有限采样。

### 原生 Search 与静态 Inspect

打开窗口并直接导入完整指标：

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy RemoteSigned -File "C:\Document\Indescribable\AutoLens\AutoLens.ps1" -Mode Gui -Config "C:\Document\Indescribable\AutoLens\MWIR7_requirements.json"
```

运行已授权 CODE V 安装上的原生搜索，输出到新的目录：

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy RemoteSigned -File "C:\Document\Indescribable\AutoLens\AutoLens.ps1" -Mode Search -Config "C:\Document\Indescribable\AutoLens\MWIR7_requirements.json" -OutDir "C:\Document\Indescribable\AutoLens\runs\mwir7_trial_001"
```

`-OutDir` 可省略，默认创建带时间戳的 `runs` 子目录。指定输出位置时，请为每轮搜索使用新目录。搜索会独占目录直到结束。如果目录正在使用，或已含状态、结果、候选等运行产物，命令会报错并保留原记录。

`Search` 和 `Inspect` 未传 `-Config` 时，默认读取根目录的 **MWIR7_requirements.json**。GUI 默认恢复根目录的 `spec.json`。

只检查请求与已有静态结构库：

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\AutoLens.ps1 -Mode Inspect -Config .\examples\YutongCup2026_Problem2_14mm.json
```

`Inspect` 将规格、假设、未识别指标、静态库统计及最多 12 条候选输出为 JSON。`codev_home` 显示请求解析后的安装目录，`codev_executable_found` 表示该处是否找到 `codevm.exe`。即使值为 `false`，仍可在 `search.seed_dirs` 指定本地目录，预览其中的静态 SEQ。

`catalog_exclusion_counts` 按原因统计排除项。例如 `DATABASE_NOT_FOUND` 表示缺少专利库，`DIRECTORY_NOT_FOUND` 表示扫描目录缺失。空的候选列表只描述本次静态扫描。原生 LEN、生成候选、许可证和实际光学表现由 `Search` 在运行时检查。

命令行运行期间，可在另一 PowerShell 窗口请求停止：

```powershell
New-Item -ItemType File -Path "C:\Document\Indescribable\AutoLens\runs\mwir7_trial_001\cancel.request" -Force
```

终端 JSON 返回运行状态、终止原因、各类计数及报告路径。退出码 0 表示流程正常结束或按预算/取消请求收尾，不表示候选满足指标。是否可行须看 `results.json` 中的候选状态和逐项约束。

## 3. 完整 v2 请求格式

将完整设计指标放在 `requirements`，搜索资源与预算放在 `search`。下面是可复制的可见光流程示例；这些数值不是用户真实镜头的既定指标。

```json
{
  "schema_version": 2,
  "document_type": "autolens_run_request",
  "requirements": {
    "document_type": "optical_design_requirements",
    "schema_version": 1,
    "project": "visible_demo_v2",
    "system": {
      "type": "axisymmetric_refractive",
      "object_distance": "infinity",
      "image_surface": "plane",
      "min_lens_elements": null,
      "max_lens_elements": 8,
      "surface_form": "spherical",
      "intermediate_image_required": false
    },
    "first_order": {
      "codev_signed_efl_target_mm": 50,
      "efl_magnitude_target_mm": 50,
      "entrance_pupil_diameter_mm": 10,
      "paraxial_f_number_derived": 5,
      "design_half_field_deg": 15,
      "design_full_field_deg": 30
    },
    "spectrum": {
      "wavelengths_nm": [656.3, 546.1, 486.1],
      "reference_index_1_based": 2,
      "current_spectral_weights": [1, 2, 1]
    },
    "evaluation": {
      "field_angles_deg": [0, 10.5, 15],
      "field_weights": [1, 1, 1],
      "focus_rule": "single_common_nominal_image_plane",
      "per_field_best_focus_allowed": false
    },
    "image_quality": {"max_rms_wavefront_waves": 2},
    "mechanical": {
      "ttl_mm": {"max": 100},
      "last_surface_to_image_min_mm": 5
    },
    "environment": {
      "nominal_design_temperature_c": 22,
      "nominal_pressure_atm": 1
    }
  },
  "search": {
    "max_candidates": 8,
    "keep_top": 3,
    "time_budget_s": 600,
    "codev_home": "C:\\CODEV2026",
    "seed_dirs": [],
    "seed_files": [],
    "catalog_pool_size": 120,
    "random_seed": 20261112,
    "optimization_cycles": 2,
    "refinement_rounds": 2,
    "optimization_nrd": 24,
    "verification_nrd": 60,
    "ray_rings": 3,
    "ray_angles": 16,
    "generated_candidates": 4,
    "max_stage_seconds": 60,
    "discover_project_seeds": true,
    "material_variants": 2,
    "curriculum_apertures": [0.5, 0.75, 1.0]
  }
}
```

完整指标文档也可以在顶层添加 `search`，无需手工加 v2 包装。`source` 和 `overrides` 由 GUI 生成，记录来源与改动；普通手写请求无需提供。

### 单位与数据规则

| 项目 | 输入规则与实际含义 |
|---|---|
| 焦距 | `codev_signed_efl_target_mm` 保留 CODE V 符号；如有 `efl_magnitude_target_mm`，须等于其绝对值。程序不会把负焦距取正后验收。 |
| F 数、入瞳 | 至少给定一项，另一项按 `abs(EFL) / EPD` 推导；同时给定必须一致。EPD 是入瞳直径，不是物理光阑直径。 |
| 场角 | 单位度，全视场为半视场两倍。最多 41 个非负视场，须含最大设计半视场。显式场序和权重一一对应，重复场点拒绝。 |
| 波长 | 单位 nm，1–21 个，按从长到短严格递减；3.5 μm 写成 `3500`。参考序号从 1 开始，权重为正整数且数量一致。 |
| 片数 | 按实际材料段计数，胶合玻璃分开计，窗口计入；相同材料中的虚拟平面不增加片数。 |
| 总长 | 第一折射面至实际共同像面的轴向长度。`ttl_mm` 的 `min/max` 是边界，`target` 用于初始化目标。 |
| 后部间距 | `last_surface_to_image_min_mm` 是最后模型面至像面的间隙；`last_refracting_vertex_to_image_mm` 是末折射面顶点至像面的距离；`image_mechanical_clearance_min_mm` 按末片曲面轮廓检查。三者不等价，也不直接等于近轴 BFL。 |
| RMS | `max_rms_wavefront_waves` 是多色 RMS 波前误差，单位 waves，不是像斑半径、MTF 或分辨率。 |
| `null` | 指标值为 null 表示未给定；实际值为 null 表示缺测，另以状态区分。都不当成零或通过。 |
| 布尔值 | 用 JSON `true` / `false`，不接受字符串 `"false"` 或数字代替。 |
| 相对路径 | `codev_home`、`seed_dirs`、`seed_files` 相对输入 JSON 所在目录解析，支持环境变量。绝对路径更便于移动副本后复现。 |

缺失必需核心数据会拒绝请求。未知 `search` 键名会报错，防止设置拼写错误被忽略；未知非空设计要求完整保留并标记 `not_evaluated`，允许尝试搜索，但不计为已经验证通过。

### 构型与独立结构策略

在完整指标的 `requirements.structure` 中声明；旧 JSON 缺省时自动采用下列策略，并记录假设。它不改写赛题或正式设计指标，默认值不是用户提出的制造要求。

```json
"structure": {
  "enabled": true,
  "architecture": "auto",
  "stop_position": "auto",
  "limits": {
    "max_surface_slope_deg": null,
    "max_incidence_angle_deg": null,
    "max_ray_bend_deg": null,
    "max_power_concentration_ratio": null,
    "max_power_cancellation_ratio": null,
    "min_stop_clearance_mm": null
  }
}
```

`architecture` 可选 `auto`、`normal`（普通成像）、`double_gauss`（双高斯）、`telephoto`（远摄）、`retrofocus`（反远摄）、`relay`（中继）。`fisheye`、`reflective`、`catadioptric` 会被识别并保留，但当前后端明确返回不支持，不会静默换成普通折射系统。`stop_position` 为 `auto/front/internal/rear`，表示实际孔径光阑前置、内部或后置，**不是入瞳位置**。显式冷光阑要求与所选位置冲突时，规划器说明不支持原因，不擅自把前置或内部改成后置。

六项限制分别为完整清孔径曲面斜率、实光线入射角、折射偏折角、单片绝对光焦度占比、正负光焦度抵消代理量和光阑净空。三个角度须在 0° 与 90° 之间；集中比例为 `(0,1]`，抵消比例至少 1，净空单位 mm 且不小于 0。`null` 由构型规划器推导；实际值、来源和假设写入 `normalized_request.json` 的 `architecture_plan` 及候选 `measurement.structure.limits`。已有正式机械/冷光阑要求更严格时优先执行。

自动规划的最少片数只决定生成模板的搜索复杂度，**不会作为新硬指标拒绝已经良好的低片数历史处方**。`enabled: false` 对已有处方及搜索中的结构关闭额外工程偏好；**原创生成仍使用模板安全限进行初始化筛选**，该开关不取消生成器的安全限制。镜片和空气间隙不相交、实际空气光阑及完整光束证据等基础物理门禁始终保留。GUI 只改两个选择器时，隐藏的 `enabled`、六项显式限制、正式要求和完整导入原文均保留，并另记覆盖。

**名义入瞳与实体 STOP 分开评价。** 等面积入瞳采样的有效比例仍以所有发射光线为分母，遮挡和追迹失败都不会从分母删去。另对真实 STOP 边缘逐场、逐波长逆瞄准，核对实际命中残差与整圈通过情况；原来的名义 EPD 边缘不能替代实体光阑证据。这里的“全部通过”指实际采样的边缘光线，完整几何域或关键证据缺失时保留未评价状态。

实体 F 数在参考波长另用轴上主光线及 `+X/-X/+Y/-Y` 四条 STOP 边缘光线测得物方入口直径，以实际 `abs(EFL)/入口直径` 给出上下界，并检查四向一致性。它与 GUI/处方中的名义近轴 F 数分别保存于 `measurement.structure.evidence.physical_aperture`。正式范围可写在 `first_order.competition_f_number_range.min/max` 或 `first_order.f_number_range.min/max`；两者并存时取交集，空交集拒绝请求，已给边界必须为正有限数值。没有正式范围时，使用明确披露的名义 F 数 **±1% 工程默认**，记录 `acceptance_source`、`formal_range` 和 `hard`，其额外工程限制可由 `enabled:false` 关闭，基础物理证据仍必需。通过此范围不代表已经在赛题指定 F/1.8 工况完成 MTF；未实现的盖板和 MTF 表要求仍单独保留。

### 指定材料集合或固定材料顺序

`materials.final_allowed_grades` 是允许使用的精确 CODE V `GLASS_CATALOG` 名称数组。空列表表示没有给定牌号限制，不代表允许不覆盖目标波段的材料。

若必须固定每片材料，设置 `fixed_material_sequence_required: true`，同时提供 `materials.fixed_material_sequence`。它按**物方到像方、每个玻璃元件一项**排列，胶合不同材料各算一项，重复材料允许；不要按每个表面重复填写。一般长度为 2 至最大片数；负 EFL 双组中继至少 4 项，并须与给定的两组片数之和一致。未给分组时，生成器按序列长度分为两个至少各 2 片的镜组。

例如下面仅展示一个合法的 4+3 材料顺序表达形式，不表示该顺序已满足 MWIR7：

```json
{
  "fixed_material_sequence_required": true,
  "fixed_material_sequence": [
    "SILICN_SPECIAL", "GERMMW_SPECIAL", "ZNSE_SPECIAL", "ZNS_SPECIAL",
    "SILICN_SPECIAL", "GERMMW_SPECIAL", "ZNSE_SPECIAL"
  ]
}
```

把该对象放入完整指标的 `materials`。同时给出非空 `final_allowed_grades` 时，固定序列每项必须属于该列表。只有标志没有序列、给序列却把标志设为 false、片数矛盾或材料名称含命令分隔符均拒绝；历史研究候选名单不会自动当成固定顺序。固定序列仍须经安装目录波段核对和实际 CODE V 验证。

## 4. 全部公开 search 设置

下表默认值来自 `request.ps1`。GUI 演示预设另用 `max_candidates=6`、`keep_top=3`、`time_budget_s=180`；导入文件未提供这几项时继承窗口当前值，其他高级项使用请求模型默认值。JSON 中明确给定的值优先。

| 参数 | 默认值；允许范围 | 用途 |
|---|---|---|
| `max_candidates` | `8`；整数 1–200 | 最多排入真实计算队列的候选数，包括库、原生处方、生成结构和材料重启。预算可能使实际处理数更少。 |
| `keep_top` | `3`；整数 1–30 | 限定共享精修轮次的候选数，也限定优先进行最终复核的已导出候选数。超过候选预算时取候选预算。 |
| `time_budget_s` | `600`；30–86400 秒 | 整轮预算，包括来源准备、生成、原生计算与复核。协作式检查；当前调用、生成求解和清理可能跨过期限。 |
| `codev_home` | `C:\CODEV2026` | CODE V 安装目录，用于可执行文件、示例/专利和材料目录定位。 |
| `seed_dirs` | `[]` | 追加结构目录。静态 SEQ 检查所列目录；原生 LEN 查找所列目录和一层子目录，有限数量读取，不递归整盘。 |
| `seed_files` | `[]` | 明确指定原生 `.len` 或可通过静态检查的 `.seq`，可直接使用自己的可靠红外起点。 |
| `catalog_pool_size` | `120`；整数 1–1000 | 元数据预排后精读静态目录的候选池请求规模；当前目录读取器内部最多精读 600 条。不等于实际优化数量。 |
| `random_seed` | `20261112`；整数 0–2147483646 | 原创生成器随机种子，控制功率、弯曲、材料和轴向布局初始化。 |
| `optimization_cycles` | `2`；整数 0–100 | 每个原生 AUT 阶段请求的轮次。`0` 跳过局部优化，仍可做适配、测量和复核。 |
| `refinement_rounds` | `2`；整数 0–20 | 整轮搜索可用的追加精修总轮数。按当前排名选取最多 `keep_top` 个需要修复且有快照的候选，依次各试一轮，再循环分配。达到筛查目标、连续两轮无进展或无法恢复的候选退出，其余候选可继续使用剩余轮次。`0` 关闭精修。 |
| `optimization_nrd` | `24`；整数 8–480 | 粗筛、直接光斑/波前评价及原生 MTF 阶段的光瞳采样参数；原生 WFR 目标另用 `DEL`，不由此项代替。低值加快探索，不代替最终复核。 |
| `verification_nrd` | `60`；整数 16–960 | 保留候选复载像质的采样密度；有明确门限的 MTF、波前和 RMS 点列再加密至两倍、最多 960，分别检查变化与门限。 |
| `ray_rings` | `3`；整数 1–16 | 几何有效光线比例检查的等面积光瞳环数；原创生成的最终双网格还按此值加密，见下文。 |
| `ray_angles` | `16`；整数 8–128 | 每环方位角采样数；与环数共同控制光线数量，也提高原创生成双网格密度。 |
| `generated_candidates` | `4`；整数 0–100 | 请求生成的原创起点数，`0` 仅用已有来源。不是保证数量；受生成配额、结构筛查及最终队列上限限制。 |
| `max_stage_seconds` | `60`；5–3600 秒 | 单个异步原生优化阶段上限，也受整轮剩余预算限制。超时尝试停止该阶段并恢复快照。 |
| `discover_project_seeds` | `true` | 从指标 `sources` 中确实存在的源文件所在目录查找 LEN，不扫描网络链接或任意父目录。 |
| `material_variants` | `2`；整数 0–30 | 在总候选预算内，将材料重启轮流分给已入队的不同原生 LEN。每个母体使用自己的替换优先序。固定材料序列或设置为 `0` 时关闭。 |
| `curriculum_apertures` | `[0.5,0.75,1.0]`；每项 0.1–1 | 生成候选的渐进孔径阶段，同步渐进视场。缺少 `1` 时补全孔径。阶段保留决策和最终验收都恢复完整规格。 |

这些默认值是小规模搜索设置，不是达到设计指标所需资源的估计。先看约束缺口，再决定增加候选、轮次、阶段时间或采样；只增加同一失败结构的轮次未必有帮助。

### 快速检查与完整搜索

“快速”和“完整”是使用方式说明，不是额外的模式开关。先用 `Inspect` 检查输入和静态来源；窗口演示的 180 秒预算用于短轮探索，仍执行相同结构门禁，不会因时间短而放宽验收。保留完整指标进行更充分的搜索时，明确配置候选数、总预算、原生阶段时间和复核密度，并提供可靠起点；`keep_top` 决定优先安排多少条最终复核，不能把所有排队候选都保证为已复核。

原创生成单独获得 **`min(45 秒, time_budget_s × 20%)`** 的内部配额：180 秒请求对应 36 秒，600 秒请求对应 45 秒。配额用完就保留此前已经完整筛查的起点，并把中断原因写入 `generated/generation_diagnostics.json`；未完成的数值尝试不会导出为候选。已有库或原生来源可继续进入后续计算，`source_summary.json` 记录生成配额、实际耗时和原因。全局停止与总预算始终优先；这些检查是协作式的，当前一步计算和清理可能超过标称期限。此调度不需要新增 JSON 字段或 GUI 设置；单纯增加总预算不会把生成配额提高到 45 秒以上。

## 5. 搜索实际如何执行

### 来源与原创生成

程序读取显式种子和允许发现的项目 LEN，再结合 CODE V 专利和示例处方。LEN 按文件内容的 SHA-256 去重。SEQ 经静态解析后，按实际送入 CODE V 的完整规范化文本去重。显式文件与库目录指向同一处方时保留显式来源，释放的名额可以给下一个起点。专利按各自处方比对。原创生成另保留构型及其约束，相同文本若有不同生成策略，仍可单独计算。此规则只识别明确重复，轻微弯曲差异或不同的处方文本可以分别入队。

在 `source_summary.json` 中，`duplicate_sources_skipped` 记录跳过的重复来源数，`queue_selection` 按执行顺序列出起点、来源、母体及材料重启编号。实际精修轮次与各候选的停止原因见 `results.json` 的 `source_summary.refinement`。

原创生成器由本项目 PowerShell 与内嵌 C# 实现：按构型的光焦度符号、弯曲、分组及光阑位置初始化球面起点，用厚透镜近轴 ABCD 模型和有界阻尼最小二乘构造近轴解。自动策略参考焦距符号、相对总长、后焦、F 数和视场；普通、双高斯、远摄、反远摄和中继具有不同模板。固定材料序列决定实际片数并须与模板兼容。负 EFL 中继使用两个至少各 2 片的镜组，支持 MWIR7 的 4+3 分组及一个实中间像。生成或模板不支持的原因明确记录。

**参考波长的近轴模型、估算口径、近轴收敛和几何代理分数只用于初始化。** 生成结构必须随后使用 CODE V 真实材料、完整波长、视场和孔径测量。生成失败不会记成光学通过；可用的已有来源仍可继续搜索。

生成材料须覆盖整组输入波长，不会把可见材料自动当作红外材料。默认可见材料池有 **7 种**：`BK7_SCHOTT`、`F2_SCHOTT`、`SF5_SCHOTT`、`NSSK2_SCHOTT`、`NSK2_SCHOTT`、`NSK16_SCHOTT`、`F5_SCHOTT`。输入含大于 780 nm 的波长时，还加入 `SILICN_SPECIAL`、`GERMMW_SPECIAL`、`GERMLW_SPECIAL`、`ZNS_SPECIAL`、`ZNSE_SPECIAL`；所有候选仍按安装目录的实际拟合范围覆盖整组波长才可使用。显式 `final_allowed_grades` 替代默认池。初始化目前支持目录中的 Standard Sellmeier 和 Glass Manufacturer Sellmeier 方程，未知名称、越界波长及不支持方程会记录排除原因；固定序列中任一项不可用则报错。材料选择、拟合范围、初始化折射率来源与排除项保存在结果候选的 `generation.material_selection`。

原创生成阶段的**实体 STOP 口径是有界设计变量**：当前按其近轴初值的 0.9–1.1 倍离散尝试，接受仍受实际 F 数范围、光线和几何门禁共同限制。每次改口径都重新逆瞄准真实边缘、追迹全部指定场点和波长，按新光束包络重算清孔径 CA，再检查完整球面轮廓上的玻璃厚度、空气间隙、STOP 前后净空和实际 F 数。空气光阑位置也须重新满足邻片轮廓净空，不能沿用旧口径的通过结果。**请求的名义 EPD 保持不变**；等面积光束分母也保持不变，不能通过缩小分母掩盖遮挡。尝试范围、每步结果和实际 F 数记入 `generation.physical_stop_scale_search`。

放行原创起点前，生成器使用两个不同密度的等面积入瞳网格，默认分别为 **6 环 × 32 方位角**、**8 环 × 48 方位角**；对输入场点加轴上点、覆盖全部波长，并各自增加真实 STOP 边缘整圈与主光线。设用户采样为 `r=ray_rings`、`a=ray_angles`，第一网格为 `R=max(6,2r)`、`A=max(32,2a)`，第二网格为 `max(8,R+2)`、`max(48,A+16)`。两个网格独立通过：生成器要求各自有效比例至少为 `max(98%, 正式下限)`，不合并分母抵消某个网格的失败。逐网格数量和结果保存在 `generation.initialization_ray_screens`。这些仍是生成器的有限采样筛查，不能替代随后独立 CODE V 的结构、像质和加密收敛验收。

生成家族还要求 `abs(EFL) >= 0.1 mm`、半视场小于 70°，比基础请求解析数值范围更窄。正 EFL 且要求实中间像、单片新结构及其他拓扑暂不由这些家族构造。目录覆盖和初始化方程可用仍不证明材料透过率、温度适用或成像质量，最终使用真实 CODE V 验证。

离散材料重启由 [material_restarts.ps1](material_restarts.ps1) 按已测几何缺口安排优先级，并限制为覆盖目标波段、满足允许牌号的材料；本次 MWIR7 起点优先尝试第 5 片改为 ZnSe。未给机械门限时仍可生成合法谱材多样性起点，固定材料序列不替换。曲率修正只在参考波长近似保持单片薄透镜光焦度项，**不保证厚透镜功率、系统 EFL、瞳位置或像差不变**；应用后必须重新执行 CODE V 优化与完整测量。

### 真实局部优化与验证

引擎创建独立 `CodeV.Application` 会话，应用全部波长、权重、场角、温度、压力及入瞳，检查共轭和 EFL 符号。正负号不匹配的旧处方会拒绝，不用负尺寸缩放伪造物理反转。

局部优化使用原生 AUT，变量包括折射面曲率、可用物理厚度与间隔；有符号 EFL、完整几何边界和已给像质要求进入原生阶段。有 Nyquist MTF 目标时，先用 WFR 波前阶段改善起点，再用原生 FRE 衍射 MTF 目标；几何仍未满足时，追加精修可交替使用 WFR 与 MTF。最差单波长验收采用分波长短阶段，随后恢复原光谱并重新测量全部所需波长；这不等价于同时求解全局最差值。每阶段保留序列、输出和快照，连续优化中材料固定。

- **原生 FRE 与像元方向。** [native_mtf.ps1](native_mtf.ps1) 使用 `FRE / AZI / TGM / WTM`，默认 `DIF NO` 以有限差分避开本起点曾失败的解析导数拟合；标称波前拟合仍可能失败。系统 MTF 门限按同一像元模型换算为光学目标；RAD/0° 对应 X 光敏宽度，TAN/90° 对应 Y 宽度。TGM 是优化等值目标，独立验收仍按原来的下限，像元模型缺失仍保留条件说明。
- **WFR 独立采样。** 原生波前目标显式使用 `WFR YES / DEL 0.22 / DIF NO`；`DEL` 与 MTF、粗筛及复核的 NRD 是不同设置。各阶段完成后都恢复共同标称像面、完整场/光谱/孔径再评价。
- **硬几何与尺度。** [geometry_constraints.ps1](geometry_constraints.ps1) 把球面全口径厚度、间隙、比例、斜率、总长和冷光阑净空等已给边界写成原生硬约束，并用 `1e-4` 相对量向更严格方向留优化余量；正式要求不变。原生 FRE 的 PTC 贡献按真实日志确认是 `weight² × residual²`，据此修正与像质项的相对尺度；不套用旧 ERR CON 的通用 `1e6` 系数。历史权重证据已归档在 [.runtime 的 0.3 验证备份](.runtime/backups/autolens_0_3_validation_20261112_083917_780.zip) 内，条目为 `v3_work/native_mtf_validation/native_mtf_weight_evidence.json`，不是当前根目录文件。

所有场点和波长共用一个标称平面像面。生成候选可以先在较小孔径/视场下探索，但最佳结构的接受或回滚只比较相同完整规格、相同采样的结果。预算有余且仍未通过时，可按 `refinement_rounds` 继续短轮精修。

保留自 0.3 引入的最多 **4 次**有界工作态尝试：允许严格改善机械几何、且不破坏已经满足约束的临时结构写入 `working.len`，供后续恢复像质；它不直接替换公开处方或最终验证。上限为 `锚分 + max(0.05, r × 锚分)`：WFR 的 `r=3`，其他阶段 `r=0.25`，通常对应锚分的 4 倍与 1.25 倍，小分数时保留 0.05 绝对余量。**已接受轨迹的上限跨阶段保留，直到产生新内部最佳快照才重置；拒绝或保存失败不能扩大上限。** 不同采样、缺测或无效证据不能进入该工作态。

保留候选保存 LEN、导出 SEQ，再复载测量，核对焦距、结构数量和光谱设置，按完整场/波长得到波前、MTF、几何和光线结果。对明确给定的像质门限分别进行加密复核：MTF 绝对变化不得超过 0.03，波前或 RMS 点列直径相对变化不得超过 10%；加密结果也须满足各自阈值。没有门限的诊断量不额外阻塞另一像质目标的收敛验收。导出复算不一致、复核未完成或已经到达 NRD 960 而不能继续加密时，不宣称加密收敛通过。评分下降只用于选择起点，不能代替逐项验收。

0.4 最终 CODE V 结构复核的面积采样至少为 **8 环 × 48 方位角**，精确规则为 `max(8,2×ray_rings)`、`max(48,2×ray_angles)`；实体光阑边缘另按同样方位数追迹。该密度与像质计算的 NRD 分开记录。任何场点、波长的结构门槛失败都会撤下公开 LEN/SEQ，即使较粗采样曾通过。

最终排序和 HTML 共用 [selection.ps1](selection.ps1)：结构可用者先按光学验收、条件结论、部分验证、已测失败分组，再比较最终测量分数。结构不可用或缺证据者单列诊断，永不因低分进入推荐。结构修复分量使用硬检查的正归一化违约量平方、每项最多 25 分；缺数值的明确失败或缺证据项各 1 分，同路径只计一次。报告单列分量；评分不能替代硬门禁。`screening_score/rank` 仍仅用于同采样接受/回滚，`verification.*` 参与验收而不重复计分。

`Test-AL2Export` 将内部 `search_state.seq`、`measurement.json`、`verification.json` 先准备并验证，再成套提交和更新内存；结构门禁通过后才推广公开 LEN/SEQ。取消或提交失败保留/恢复原匹配结果；回滚失败撤销可用文件链接。接受新精修处方会立即使旧验证失效，须重新复核。

## 6. 支持范围与条件模型

当前完整执行与球面轮廓验收范围为：**轴对称、无穷远物方、全折射、单构型、共同平面像面、居中圆形清孔径的球面系统**。支持正/负有符号 EFL，以及两组间实近轴中间像诊断。`surface_form: "spherical_or_aspherical"` 可表达更宽泛要求，但原创生成和完整轮廓验收仍是球面模型；不能据此推断已实现非球面、变焦、有限共轭、偏心倾斜、自由曲面或反射/折反系统的全面设计。

| 请求构型 | 当前处理与命名边界 |
|---|---|
| `auto` | 按指标安排适用折射模板；报告给出保留到最终处方的实际构型证据，自动选择不等于已证明家族特性。 |
| `normal`、`double_gauss` | 支持普通成像与双高斯布局的球面起点，具体片数、功率分配和实体 STOP 须通过模板及实际结构检查。 |
| `telephoto` | 支持远摄模板；显式要求还检查从第一折射面至像面的 TTL / `abs(EFL)` 小于 1。 |
| `retrofocus` | 支持反远摄模板；显式要求还检查末折射面顶点至像面的距离 / `abs(EFL)` 大于 1，此处不是近轴 BFL 定义。自动策略的前负后正广角备选标为 `negative_front_wide_angle`，不据符号排列宣称长后焦已成立。 |
| `relay` | 支持负 EFL 的两组中继与组间实近轴中间像；不扩展为任意多组、任意共轭中继。 |
| `fisheye`、`reflective`、`catadioptric` | 识别请求但后端不支持，明确给出原因；鱼眼投影、镜面符号/遮拦及折叠光路没有通过普通折射模型替代实现。 |

| 项目 | 已执行计算 | 结论范围 |
|---|---|---|
| 一阶与任务一致性 | 有符号 EFL、EPD、F 数、场/波长向量、温压、单构型和共同像面 | 没有 EFL 正式容差时采用幅值的 0.01%，至少 0.0001 mm，并记录假设。 |
| 几何与制造边界 | 片数、TTL、顶点间隔、完整有效口径球面轮廓、厚度、间隙、厚度比、径厚比、斜率 | 基于实际球面和清孔径，不含未建模镜框、支承平边或额外窗口。 |
| 中间像 | 两镜组间实近轴交点、片数组合和实光线诊断 | 近轴交点不证明中间像清晰或系统像质满足。 |
| 冷光阑 | 位置、形状、直径、至像面距离及末有光焦度曲面的完整口径净空 | 冷屏效率、瞳匹配和杜瓦接口缺少完整模型时未评价。 |
| 波前 | 指定场点的多色、共同标称像面 RMS 波前误差 | 单位 waves；无门限不代表像质达标。 |
| RMS 点列与主光线角 | 有明确门限时计算共同像面 RMS 点列直径、各场各波长主光线相对像面法线的夹角 | 点列单位 mm，执行复载及加密采样复核；角度单位 °。 |
| 衍射 MTF | 指定频率、场点 RAD/TAN；最终复核有多色及逐波长 MTF | 验收场域或光谱/方向汇总规则缺失时给条件诊断。 |
| 像元响应 | 光学 MTF 与均匀矩形光敏区域模型组合 | 光敏尺寸未知时采用像元间距理想模型，系统结论带条件，不等于实测探测器响应。 |
| 畸变 | 主光线高度相对固定目标有符号 EFL 的理想像高 | 不重新拟合焦距改善畸变；轴上百分比无定义。场域/波长规则未明确时有条件。 |
| 有效光线比例 | 等面积入瞳采样，分母含全部发射光线，区分遮挡与追迹失败 | 是几何通过比例，不是材料透过率、冷屏效率或相对照度。 |
| 材料 | CODE V 折射率、材料拟合波段及已给牌号列表 | 拟合波段有效不代表透过率足够或可采购；温变、镀膜、供应商级数据需独立模型。 |
| 标称温压模型 | 同时设置参考 TEM/PRE、各面实际 TMS/PRS 与 ATP；逐材料核对运行时 dn/dT 公式可用性及目录测量温度 | 无可用温变公式且目录条件与目标不符时明确标为有条件，不能因开关打开而通过；标称设计尺寸不自动完成热胀冷缩或全温区验证。 |
| 公差、环境及其他要求 | 保留原文，输出已实施或未评价状态 | 标称优化不自动完成 Q5、蒙特卡洛良率、热补偿、全温区、杂散光、鬼像或冷反射验证。 |

缺省场点为 `0 / 0.7 / 1.0` 倍最大半视场，零半视场只有轴上点。缺省场权重和谱权重为等权；缺省名义温压为 22°C、1 atm。未给 Nyquist 而有 X/Y 像元间距时，按较大间距推导较低的轴向 Nyquist；未给 MTF 频率表时取其 1/4、1/2、1 倍。

明确给了 MTF、RMS 波前或 RMS 点列直径中的任一目标即可进行对应像质验收，不要求同时给出三种门限。三者都没有时仍可搜索和排序，但保持部分验证。正式 MTF 验收应补齐场域、光谱/方向汇总；包含像元响应时还应提供光敏尺寸。例如 `mtf_acceptance_field_scope: "full_design_field_all_samples"` 与 `mtf_acceptance_spectral_and_direction_aggregation: "worst_case_polychromatic_rad_tan"`。完整输入被保留不代表每个工程模型已实现，以逐项状态为准。

## 7. 结果文件与状态

先打开本轮 **report.html**：可用结构与诊断记录分区显示，含原生处方轮廓、实际采样光路、逐项结构和正式约束、同采样优化分数、独立复核、MTF 曲线和数值。`layout.svg` 来自 CODE V 实光线交点，遮挡光线在首个阻挡面终止，横纵坐标使用相同毫米比例；诊断光路不会改变失败状态。显示值会舍入，JSON 保留完整结果。

| 文件或目录 | 内容 |
|---|---|
| `effective_request.json` | 本轮输入快照，保留完整原始请求。 |
| `normalized_request.json` | 实际规范需求、搜索设置、原来源、覆盖记录、假设及有效 `architecture_plan`。 |
| `status.json` | 阶段、进度、优化/复核/结构可用/光学通过计数、状态和报告路径，供 GUI 轮询。 |
| `results.json` | 完整候选、约束、测量、阶段、来源、假设和终止原因。 |
| `report.html` | 可直接打开的报告；完整数据链接到同目录的 `results.json`。 |
| `source_summary.json` | 来源检索、生成数量及排除原因。 |
| `session.json`、`codev.log` | 本轮 CODE V 会话记录、命令和回应。 |
| `generated\*.seq` | 生成器的原始静态起点，尚不代表已完成真实光学验证。 |
| `candidates\…\best.len`、`candidate.seq` | 结构门禁通过且配对保存的公开处方；仍须核对光学验收状态。 |
| 候选内 `search_state.len`、`search_state.seq` | 内部搜索与诊断快照；通过 `files.diagnostic_lens/diagnostic_sequence` 引用，不作为推荐结构。 |
| 候选内 `baseline.json`、`measurement.json`、`verification.json` | 基线、当前评价和完成的独立复核证据；未完成阶段可能没有对应文件。 |
| 测量目录内 `layout.svg`、候选 `files.layout` | 与该次测量对应的真实采样光路图；可用和诊断记录均能查看。 |
| 候选内 `phase_*`、`refinement_*` | 优化序列、原生日志、阶段快照和完整规格复测。 |
| 候选内 `working.len`；结果中的 `search_state` | 有界探索快照、锚点、尝试数和已接受上限；不是最终验收结果。 |
| `worker.stdout.log`、`worker.stderr.log` | GUI 后台进程输出；CLI 输出直接进入终端。 |

| 候选状态 | 含义 |
|---|---|
| `feasible` | 已定义、已实现的定量验收项通过，并完成要求的独立复核；不扩展为全部制造、环境或供应链资格。 |
| `conditional` | 数值满足相应条件，但存在明确假设，例如理想像元响应或未明确验收汇总。 |
| `partially_verified` | 有可评价结构，但复核未完成、要求缺测、未知硬约束未评价，或未给像质门限。 |
| `constraint_failed` | 结构门禁已通过，但正式光学/机械验收存在实测失败；可用作继续优化起点，不代表光学合格。 |
| `structure_unusable` | 结构硬检查失败；只保留诊断，不进入推荐 LEN/SEQ。 |
| `structure_not_evaluated` | 结构门禁缺证据或无法完整评价；旧版本未执行结构门禁的记录也不自动当作可用。 |
| `compute_failed` | 导入、追迹或测量未得到可用结构结果。 |

单项正式约束有 `pass / fail / conditional / not_evaluated / unspecified`；结构检查另有只说明、不作硬失败的 `diagnostic`。条件模型下 `violation > 0` 仍标红并保留模型说明。`optimized` 不表示改善，`verified` 不表示通过；`usable_seed` 表示有可用处方，`optical_feasible`（兼容 `feasible`）才表示已定义光学验收项通过。报告始终将结构与光学两种结论分开显示。

达到时间预算通常以 `state: "completed"`、`termination_reason: "time_budget_reached"` 收尾；用户停止为 `cancelled / user_cancelled`。中断保留已记录候选，不把未完成测量补成成功，不自动续跑；再次尝试使用新目录。

## 8. 加入自己的起点与排查

原生 `.len` 可直接写入 `search.seed_files`。SEQ 应是完整静态处方，例如使用 CODE V `WRL` 导出后加入 `seed_files` 或 `seed_dirs`。原始文件不作为优化输出覆盖；适配、优化和导出均在本轮目录进行。

| 现象 | 优先查看与处理 |
|---|---|
| JSON 导入失败 | 检查字段、单位、数组长度、布尔类型以及 EFL/EPD/F 数、全/半视场一致性。JSON 不接受注释或尾随逗号。 |
| 没有兼容候选 | 查看 `source_summary.json` 的生成和来源排除原因；提供可靠原生 LEN；核对波段、片数、分组和场角。 |
| CODE V 无法启动 | 检查 `codev_home`、`codevm.exe`、已注册的 `CodeV.Application` COM 与许可。 |
| GUI 后台退出却没有终止状态 | 查看本轮 `worker.stderr.log` 和 `worker.stdout.log`，不按进度条判断成功。 |
| 有生成文件但没有合格结构 | 检查真实测量中的材料波段、口径追迹、曲面相交、焦距与像质缺口。 |
| 优化阶段失败或超时 | 界面给出约 2000 字符以内的关键错误、相邻行、命令和日志位置；完整原生输出保存在 `codev.log`，阶段另有 `phase_*_native.log`。普通 warning 不直接当成计算失败。 |
| MTF 好看却仍有条件 | 核对光敏尺寸、验收场域/汇总、材料、完整孔径及加密采样；单条曲线不代替完整约束。 |

## 9. 与 DeepLens / AI4Optics AutoLens 的关系

参考项目 [DeepLens](https://github.com/vccimaging/DeepLens) 已将自动设计工作指向 [AI4Optics/AutoLens](https://github.com/AI4Optics/AutoLens)。后者基于 DeepLens 的可微光学框架，使用 PyTorch、梯度反传与渐进训练进行自动设计；可阅读其 [官方项目说明](https://github.com/AI4Optics/AutoLens) 和 [研究论文](https://www.nature.com/articles/s41467-024-50835-7)。

本目录程序独立使用 PowerShell、原创 C# 与 CODE V：PowerShell 组织请求与多起点搜索，C# 生成近轴球面起点，CODE V 执行真实材料追迹和原生优化。它参考随机多起点、由易到难和物理验收的方法思路，**没有安装、调用或复现 PyTorch 版 DeepLens/AutoLens，也不声称已训练镜头生成模型**。同名不表示属于上游项目或与其性能等价。

### 与商用软件的搜索功能对照

| 设计任务 | 商用软件公开的功能 | AutoLens 的实现 |
|---|---|---|
| 找到多个值得比较的解 | OpticStudio Global Search 从起点探索不同形态并保留较好的系统。CODE V Global Synthesis 使用定向搜索寻找评价函数的不同低谷。 | 从显式种子、静态库及生成器排队，合并重复输入，并把离散材料重启分给多个母体。不同输入也可能收敛到同一结构。 |
| 改进已有候选 | OpticStudio Hammer 可从已有的较好解继续搜索。 | 在固定总轮数内分配原生 CODE V AUT 精修，对完整规格复测后决定接受或恢复。报告列出各起点的实际轮数。 |
| 在验收通过的镜头之间取舍 | 不同软件的内部评价函数和接受逻辑需要单独校准。 | `results.json` 的 `verified_tradeoff` 保存同一请求下可比、已通过独立验收的结果。在总长和最差场波前 RMS 两项上，剔除被另一候选全面追平且至少一项严格超越的解，保留并列者。 |

厂商对搜索机制的说明见 [Ansys Global Optimizer](https://ansyshelp.ansys.com/public/views/secured/zemax/v26103/en/opticstudio_user_guide/OpticStudio_Help/topics/Global_Optimizer.html)、[Ansys Global Optimization Capabilities](https://ansyshelp.ansys.com/public/views/secured/zemax/v26103/en/opticstudio_user_guide/OpticStudio_Help/topics/Global_Optimization_Capabilites_of_OpticStudio.html) 和 [Keysight CODE V 产品说明，第 5 页](https://www.keysight.com/content/dam/keysight/en/doc/ungate/brochures/CODE-V-Optical-Design-Software.pdf#page=5)。

### 2026-12-02 三片镜头实测

任务采用 50 mm、F/10、半视场 5° 的三片球面可见光镜头，固定 BK7/F2/BK7，在 0°、3.5°、5° 三个视场复核。旧版和新版 AutoLens 用同一份请求、同一台机器和 CODE V 2026。输入依次为处方 A、仅多一个换行的 A、处方 B，共有两个候选名额、两轮追加精修和 600 秒总预算。表中 RMS 是在共同像面、NRD 60 采样下测得的最差场多色波前 RMS，越低越好。

| 搜索方式 | 实际计算的起点 | 最差场 RMS（waves） | 独立验收结果 | 墙钟用时 |
|---|---|---:|---|---:|
| AutoLens 改动前 | A、A | 0.50816 | 两个记录对应同一份合格处方 | 95.59 秒 |
| AutoLens 改动后 | A、B | 0.50816（A） | A 通过；B 用完两轮精修后仍有结构违规 | 130.08 秒 |
| CODE V 原生 Global Synthesis | A | 0.26842（新解 #1） | 新解的焦距、F 数及光阑边缘通光未通过 | 搜索 61.03 秒，另加复核 22.97 秒 |

新版将第二个名额留给了不同的处方，两版最终合格镜头相同。A 的总长为 59.9465 mm，加密至 NRD 120 时最差场 RMS 为 0.50769 waves。新版花在 B 上的两轮精修增加了耗时，本例未获得更低 RMS 的合格解。

原生 Global Synthesis 从与 A 相同的优化前 LEN 出发，保留该阶段的材料、变量、评价函数和约束，将 `GS NO` 改为 `GS YES` 并设 `TIM 1`。到达 1 CPU 分钟限额时，它保存了一个新解。直接复核该 LEN，得到焦距 49.59349 mm、F 数 9.91870，两者均超出本请求的允差。最差场 RMS 在 NRD 120 下为 0.26829 waves，但 8×48 结构复核发现 3.5° 场在三个波长上各损失 2 条实体光阑边缘光线。两种搜索的预算和起点数不同，墙钟数据只描述这次运行。OpticStudio 的对照依据为上列厂商文档。

本地证据见 [同一份输入请求](runs/multistart_20261202_mx5wzk0n/request.json)、[改动前报告](runs/multistart_20261202_mx5wzk0n/before/report.html)、[改动后报告](runs/multistart_20261202_mx5wzk0n/after/report.html)、[Global Synthesis 运行参数](runs/multistart_20261202_mx5wzk0n/native_gs/gs_run.json) 和 [新解逐项复核](runs/multistart_20261202_mx5wzk0n/native_gs/comparison.json)。

## 10. 历史记录：0.2 验证

本节三例和取消探针属于 **0.2 历史运行**，保留当时的数值、状态和报告，不作为 0.3 的性能结论。

2026-11-12，在指定设备的 Windows PowerShell **5.1.26100.9818** 与 CODE V 2026 上完成以下验证。原用户 CODE V 会话持续保留；每轮光学计算使用单独创建的会话。

请求模型 **26/26**、固定材料序列 **11/11**、追加精修参数 **10/10**、静态 SEQ **139/139**、GUI 状态流 **6/6**、点列与多像质复载验收 **17/17** 通过。另验证了文件占用导致的中途提交回滚、取消时旧最佳文件保留、固定材料时禁止替换，以及真实目录来源范围。GUI 已实测导入、点击开始、后台工作进程、结束恢复与报告入口；完整隐藏要求、source、overrides 保留。上述参数、状态和事务检查不等同于光学设计达标。

### 从零生成：三片球面系统通过独立验收

给定 50 mm、F/10、半视场 5°、656.3/546.1/486.1 nm、最多 3 片、RMS 波前不超过 2 waves，以及固定材料顺序 `BK7_SCHOTT / F2_SCHOTT / BK7_SCHOTT`，程序新生成并优化了一个三片起点。它使用目录测量条件一致的 22°C、1 atm；没有复用已有镜头的曲率或间隔。

| 实测项目 | 结果 |
|---|---|
| 本轮搜索 | 95.403 秒；2 个候选，其中 1 个从零生成并最终 **feasible** |
| 有符号 EFL | 49.9997647 mm |
| TTL | 59.4818848 mm，低于本例 100 mm 上限 |
| 最差加密 RMS 波前，NRD 120 | 0.319846 waves，低于本例 2 waves 门限 |
| 逐项记录 | 93 项通过、70 项未给定，测量错误为 0 |
| 导出复核 | LEN 复载、SEQ 往返和加密波前收敛通过 |

本例没有指定 MTF、全温区或公差良率门限，不能据此推断这些项目达标。另一专利候选因材料不满足固定序列等要求被正确排除。

报告：[三片球面从零生成验证](runs/generated_triplet_20261112/report.html)。新生成处方为 `runs/generated_triplet_20261112/candidates/02_generated_spherical_3_001_20261112/best.len`，同目录提供 SEQ、测量和完整生成记录。

### 既有可见光起点：多指标与单波长优化

配置为 50 mm、F/5、半视场 15°、656.3/546.1/486.1 nm，指定 23°C、1 atm。RMS 波前与点列门限在全部三个场点验收；单色 RAD/TAN 光学 MTF 在探测器有效范围内的 F1/F2（0°/10.5°）验收。

| 实测项目 | 结果 |
|---|---|
| 搜索 | 74.417 秒；1 个候选，4 个原生阶段完成，1 个完成独立复核 |
| 有符号 EFL | 50.0000000000 mm |
| 最差加密 RMS 波前，NRD 120 | 0.715904 waves，门限 2 waves |
| 最差加密 RMS 点列直径，NRD 120 | 0.0388188 mm，门限 0.05 mm |
| 验收场内最差单色 RAD/TAN 光学 MTF，17.8571429 lp/mm | 0.596263，门限 0.1 |
| MTF 60→120 最大绝对变化 | 0.00278170，小于 0.03 |
| 导出和像质复核 | LEN 复载、SEQ 往返、MTF/波前/点列加密收敛均通过 |
| 逐项状态 | 108 项通过、67 项未给定、3 项有条件；没有已测数值失败项 |
| 最终状态 | **conditional** |

条件原因是起点混用了 `SK16_SCHOTT`（目录测温 22°C）与 `F4_HOYA`（23°C），这几个介质的运行时 DNF 均为 0。统一 23°C 下，不能宣称 SK16 的折射率已完成温度修正。程序因此保留条件状态，虽然本例的数值像质门限全部通过。这里验收的是光学 MTF，没有将未知的实际像元响应计为通过。

报告：[可见光多指标验证](runs/visible_50mm_20261112/report.html)。完整请求位于同目录 `request.json`，可通过 CLI 指定新的 OutDir 重复运行。

### 完整 MWIR7：真实搜索、追加精修和约束缺口

正式 `MWIR7_requirements.json` 的光学及机械数值保持原样，只移除了过时的 0.1 不兼容说明。该次小规模运行使用 2 个候选（原生七片起点与新生成的 4+3 七片起点）、完整 7 场和 3 波长；约 **344.679 秒**完成，2 个都能追迹、真实优化并完成导出复载与加密验证。

本轮最佳候选来自原生起点。同一粗采样下，评分从 **34.2215 → 1.19066**；5 个追加短轮中，4 个改善结果被同步写入 LEN/SEQ/测量文件，最后一轮没有覆盖较好的旧结果。此评分是约束缺口汇总，不能解释为成像质量提升百分比。

| 最佳候选的关键量 | 实测 | 正式要求 |
|---|---:|---:|
| 有符号 EFL | −561.439687 mm | −561.4392 mm；本轮默认容差 ±0.05614392 mm |
| TTL | 1033.20559 mm | 550–1100 mm |
| 第一片全口径最小厚度 | 6.30551 mm | ≥8 mm |
| 第四片全口径最小厚度 | 7.41591 mm | ≥8 mm |
| 第一片最大/最小厚度比 | 5.34174 | ≤4 |
| S10 / S11 有效口径最大斜率 | 51.9093° / 48.8719° | ≤45° |
| 全场、全波长最大固定目标畸变 | 0.577150% | ≤0.5% |
| NRD 60 最差多色系统 Nyquist MTF | 0.00491456 | ≥0.3 |

因此 **MWIR7 本轮为 constraint_failed，尚未找到全部达标结构**。系统 MTF 按原指标缺少光敏尺寸时的明确矩形像元假设计算；原指标尚未指定正式验收场域及汇总规则，因此保留全场条件诊断。MTF 从 60 加密至 120 的最大光学变化为 0.00232935，SEQ 往返一致，但数值收敛不能弥补门限未满足。

原生起点的直接 MTF 优化阶段触发了本轮 30 秒阶段上限，随后恢复已保存最佳处方；生成候选的一次 MTF 阶段发生原生光线失败，也保留了之前完成的几何结果。报告记录这些失败，未把阶段结束或成功导出视为光学达标。全谱材料温变公式缺失、实际光敏尺寸以及 Q5 最终补偿/良率规则仍须分别明确。

报告：[MWIR7 完整搜索验证](runs/MWIR7_20261112/report.html)。本轮最佳原生结果为 `runs/MWIR7_20261112/candidates/01_seed_6510110DDF/best.len`；配套 `candidate.seq`、`measurement.json`、`verification.json` 和每阶段原生日志均在该目录。

### 取消与文件一致性

真实取消探针约 **0.990 秒**响应停止，错误为空，程序创建的 CODE V 进程退出，原有用户进程保留。这是本次观测值，不是所有原生调用的停止时限保证。文件事务检查还模拟了 SEQ 被占用，以及保存中途取消：旧 LEN/SEQ/测量保持一致，失败时不把新测量配到旧镜头上。

汇总验证记录保存在 [.runtime/release_validation.json](.runtime/release_validation.json)。各设计的真实结论以对应 `results.json`、`report.html` 与原生日志为准。

## 11. 0.3 代码级验证

以下回归已在 Windows PowerShell 5.1 通过；使用纯函数、保存的真实测量/日志及模拟光学操作，文件事务使用真实文件锁和取消注入。它们验证实现行为，不能代替具体镜头的完整光学验收。

| 检查范围 | 通过项数 | 重点 |
|---|---:|---|
| 最终排序与报告 | 31/31 | 可行三片不误降级、复核失败不误通过、复核项不重复计分 |
| 原生 MTF 计划 | 25/25 | FRE 参数、像元方向、场域、光谱与真实日志 PTC 尺度 |
| 原生硬几何 | 15/15 | 完整口径表达式、输入拒绝、更严格余量与正式要求不变 |
| 有界工作态 | 24/24 | 几何进展、目标上限、混采样/缺测/既有通过项退化拒绝 |
| 错误可观测性 | 39/39 | 关键错误保留、摘要限长、正常 warning 不抛、全日志保留 |
| 工作态与导出事务 | 26/26 | 三文件一致、取消/文件锁回滚、旧验证失效、best/working 分离 |
| 材料优先重启 | 8/8 | 合法波段与牌号、固定序列保护、几何优先与无机械门限的多样性 |
| 跨阶段上限继承 | 10/10 | 真实 WFR→MTF 恢复反例、新 best 重置、拒绝/保存失败不扩上限 |

## 12. 0.3 完整搜索记录

### MWIR7：几何缺口消除，像质仍未全部达标

本轮使用原处方及一个材料变体，结果记录的搜索时间 **452.738 秒**；2 个候选完成独立复核，7 个原生阶段全部正常完成，每阶段请求 8 cycles，原生优化用时为 2.793–6.228 秒。最佳候选为 `seed_95F24960BF_restart1`，其 5 个阶段均改善并保存了当时的 best。下表比较同一轮、同一评价规则下的原处方与最终变体，不混用 0.2 历史评分。

| 关键量 | 本轮原处方 | 最佳材料变体 | 正式要求 |
|---|---:|---:|---:|
| 最终目标分数 | 1.18638229 | 1.05443073 | 仅排序，不是通过门限 |
| 球面机械几何失败项 | 5 | 0 | 各已定义边界须通过 |
| NRD 60 最差多色系统 Nyquist MTF | 0.00491464 | 0.01269221 | ≥0.3 |
| 最大固定目标畸变 | 0.577236% | 0.671147% | ≤0.5% |

最佳变体有符号 EFL 为 **−561.4392 mm**，TTL 为 **1059.96063 mm**；最小几何有效光线比例为 **0.666667**，低于 0.7，共 9 个场/波长单元未满足该比例。最大 RMS 波前为 6.712365 waves，属于本任务未给正式 RMS 门限的诊断量。LEN/SEQ 复载一致、加密采样收敛通过，MTF 最大采样变化为 0.00368636；测量错误列表为空。

**本轮仍为 `constraint_failed`，没有找到全部达标结构。** 机械几何改善不抵消 MTF、畸变或有效光线比例失败。后续跨阶段上限继承修复已用本轮保存的真实测量完成 10 项回归；这里的光学数据来自修复前已结束的整轮运行，不把修复后的继续搜索收益记入本表。

报告：[0.3 MWIR7 完整搜索](runs/MWIR7_20261112_v3/report.html)。最佳 LEN/SEQ 与完整证据位于 `runs/MWIR7_20261112_v3/candidates/02_seed_95F24960BF_restart1/`。

继续搜索时，在 GUI 导入 `runs/MWIR7_20261112_v3/continue_request.json`：其中保留完整原指标和本轮搜索参数，起点指向上述最佳 LEN。开始后使用新的运行目录；该配置不将当前失败项改为通过。

### 三片从零生成回归：已定义指标通过

沿用 50 mm、F/10、半视场 5°、三波长、最多 3 片、固定 `BK7/F2/BK7` 材料顺序和 RMS ≤2 waves 的生成任务；0.3 完整搜索记录时间为 **124.383 秒**，3 个原生阶段正常完成，生成候选 `generated_spherical_3_001_20261112` 最终为 **feasible**。

EFL 为 **49.99976467 mm**，TTL 为 **59.48188476 mm**；最差 RMS 波前在 NRD 60 为 **0.32020769 waves**，加密至 NRD 120 为 **0.31984625 waves**。93 项通过、70 项未给定，测量错误为空，LEN/SEQ 复载及采样收敛均通过。它验证已定义的波前与几何要求，不扩展为 MTF、全温区或公差良率验收。

报告：[0.3 三片从零生成完整回归](runs/generated_triplet_20261112_v3/report.html)。光学结论来自本轮实际运行；跨阶段上限继承另有 10 项回归记录，不据此推算额外光学收益。

## 13. 0.4 请求与展示回归

在 Windows PowerShell 5.1.26100.9818 上完成了 **41 项请求、排序与报告测试**、**11 项不显示窗口的 GUI 构造/导入逻辑测试**、**7 项实际构型与光路图展示检查**，全部通过，测试过程没有启动搜索 worker 或 CODE V。

覆盖完整 MWIR7 七场点和当前有符号焦距的无损往返、宇瞳杯隐藏盖板/MTF 表保留、只改选择器的显式覆盖、错误导入原子回滚、非法策略拒绝，以及低片数良好结构不会因生成器片数偏好被拒绝。排序回归保证旧 `feasible` 标签、低评分或已完成复核不能让结构失败/缺证据处方进入推荐；实际旧宇瞳杯记录重建为独立诊断区。实际构型、实际光阑和真实光路图均保留诊断标签。

对应测试脚本为 `tests/gui_request_tests.ps1`、`tests/gui_construction_tests.ps1`、`tests/report_layout_tests.ps1`。0.2/0.3 数值属于上面的历史运行；0.4 的具体光学结论仍以新一轮完整测量及报告为准。

## 14. 0.4 结构门禁与最终原生验证

### 宇瞳杯赛题二：新的七片可用初始结构

本次保留原始 `YutongCup2026_Problem2.json` 的全部正式指标，用其已有的 8 mm 设计起点进行一候选、两次原生优化循环、完整孔径、不追加精修的短轮。新结构来自当前生成器的正常入口，随后独立 CODE V 测量、LEN 复载、SEQ 一致性核对和最终 **8×48** 结构采样均完成，实耗 **288.532 秒**。实际构型为 `negative_front_wide_angle`，内部独立空气光阑位于 S9；这是负前组广角起点，当前后顶点至像面距离不超过焦距，不能标为已验证的严格反远摄系统。生成 ID 中的 `retrofocus` 是构造模板家族名，实际分类以测量为准。

| 实测量 | 最终保留结果 |
|---|---:|
| 结构可用性 | 通过；0 项结构违规，测量错误为空 |
| 有效焦距 | 8.000000 mm |
| 首折射面至像面总长 | 14.607711 mm |
| 实体光阑边缘推导的轴上 F 数 | 1.741456；正式允许 1.7–1.9 |
| 最小全口径玻璃厚度 | 0.305699 mm；正式最小值 0.3 mm |
| 最小片间全轮廓空气净空 | 0.050486 mm |
| 光阑物侧 / 像侧全轮廓净空 | 0.061169 / 0.051000 mm |
| 最大入射角 / 单面光线偏折 | 58.802657° / 27.297719° |
| 最大单片绝对光焦度占比 | 23.158217% |
| 面积采样通过总数 | 11,496 / 11,520；覆盖 6 场 × 5 波长 |
| 最差场波面积通过率 | 98.4375%；门槛 98% |
| 实际 STOP 边缘采样 | 1,440 / 1,440 通过 |
| LEN / SEQ 复载一致性 | 通过 |

面积采样中未通过的 24 条光线在实体 STOP 截止，不会在镜片外继续形成伪折射路径。光阑边缘另作逆瞄准验证，分母不与面积采样混合。所有结论属于所记录的有限采样和当前结构工程门槛；镜筒、压圈和装配公差还没有完整建模。

**这份结果是可用初始结构，正式光学验收仍为 `constraint_failed`。** 最大主光线入射角为 **16.978203°**，超过 10°；固定目标畸变绝对值为 **7.825370%**，超过 3%。赛题分场 MTF 表、0.3 mm H-k9L 盖板实体实现、相对照度、指定材料库核验及公差良率等仍须完成相应模型和验证。实际物理 F 数通过容差范围不代表 MTF 在规定 F/1.8 下已通过。报告中的 `verification.completed=true` 与 `sequence_roundtrip=true` 也不等于所有像质采样收敛或比赛达标。

本轮两次优化循环正常完成，但优化提案未成为新的最佳处方；最终保留满足结构门槛的生成基线，不把这次尝试记为已接受的光学改进。

报告：[0.4 宇瞳杯七片结构验证](runs/YutongCup2026_Problem2_v4/report.html)。可用处方与测量位于 `runs/YutongCup2026_Problem2_v4/candidates/01_generated_retrofocus_7_internal_001_20261112/`，其中 `best.len`、`candidate.seq` 为公开起点；`verification/layout.svg` 是以原生交点绘制、横纵等比例的布局图。可在 GUI 导入该运行的 `normalized_request.json`，选择新的输出目录复现这次短轮。

### 常规三片回归与失败结构拦截

用原先生成的 50 mm、F/10、半视场 5°、BK7/F2/BK7 三片处方做完整 0.4 搜索回归，实耗 **77.111 秒**，最终 `feasible`。EFL **50.000000 mm**，TTL **59.482165 mm**，实体 F 数 **10.013881**；本次记录的 6×32 面积样本 **1,728/1,728**、实体光阑边缘 **288/288** 均通过，结构违规为零。NRD 60 最差 RMS 波前 **0.320206 waves**，加密 NRD 120 为 **0.319842 waves**，低于该演示的 2 waves 门槛，LEN/SEQ 复载与波前采样收敛通过。此回归早于最终导出密度提高至 8×48，保留原实测密度，不将历史数据改标为更密验证。

报告：[0.4 三片完整回归](runs/generated_triplet_20261112_v4_structure/report.html)。这次使用已有三片起点检验新结构门禁和完整流程，不称为又一次从零生成。原先截图对应的两片、三片失败处方也经过独立原生采样复查，分别被遮挡、全轮廓净空等门槛拒绝；原始处方未修改。

### 代码验证、目录与证据

Windows PowerShell 5.1 上汇总 **169/169** 项结构、请求、排序、报告、GUI 构造、空结果、正式 F 数范围、生成配额与取消/预算传播检查通过。它们验证程序行为，光学结果以以上两个真实运行及逐项测量为准。生成阶段 2 秒局部配额的回归能保留一条已经完成的合法种子，未完成尝试不导出。

核心新增模块：`architecture.ps1` 规划构型，`structure_rays.ps1` 收集原生光线并绘图，`structure_metrics.ps1` 独立判定结构，`structure_constraints.ps1` 生成局部优化约束。正式入口仍为 `Start.cmd` / `AutoLens.ps1`。

发布摘要位于 `.runtime/release_manifest.json`，完整验证摘要位于 `.runtime/release_validation.json`，安装检查位于 `.runtime/installation_check.json`。开发脚本、原始试验和失败运行压缩归档到 `.runtime/backups/`；具体 ZIP 路径、逐文件哈希清单及验证结果记录在发布摘要的 `evidence_archive`。两个最终验证运行保留在 `runs/`，既有用户运行和原始 JSON 不移动。

结构规则参考 [Ansys 光线瞄准说明](https://optics.ansys.com/hc/en-us/articles/42661778056083-How-to-use-Ray-Aiming)、[Edmund 可制造镜片设计指南](https://www.edmundoptics.com/knowledge-center/application-notes/optics/tips-for-designing-manufacturable-lenses-and-assemblies/) 与 [OSLO Optics Reference](https://lambdares.com/hubfs/Support/support/OSLOOpticsReference_Sep21.pdf)。角度、功率集中度等默认值是本项目明确披露的初始化工程策略，不作为统一制造标准或公差良率证明。
