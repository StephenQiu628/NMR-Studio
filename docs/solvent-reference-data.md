# 溶剂参考数据

0.9.2 内置 **22 种溶剂**，用于 ¹H / ¹³C 定标及专业 TXT 的样品溶剂选择。主界面显示中文名与公式／缩写，可搜索中英文、缩写和化学式；TXT 使用简洁名称。D₂O 没有 ¹³C 参考线，故碳谱的定标菜单为 21 种，TXT 样品溶剂菜单仍为 22 种。

## 覆盖范围

2026-12-03 对 [Mestrelab 官方下载](https://mestrelab.com/download)的 Mnova 17.0.1-41952 默认化学位移参考表作只读核对：含 17 种溶剂及单列的 TMS 标准。本版本覆盖全部 17 种，并额外提供 TFE-d₃、HFIP-d₂、IPA-d₈、邻二氯苯-d₄、1,1,2,2-四氯乙烷-d₂。

| Mnova 默认名称 | NMR Studio ID |
| --- | --- |
| Acetic Acid-d4 | acetic-acid-d4 |
| Acetone-d6 | acetone-d6 |
| Acetonitrile-d3 | cd3cn |
| Benzene-d6 | c6d6 |
| Chloroform-d | cdcl3 |
| Cyclohexane-d12 | cyclohexane-d12 |
| Deuterium Oxide | d2o |
| N,N-Dimethylformamide-d7 | dmf-d7 |
| Dimethyl Sulfoxide-d6 | dmso-d6 |
| 1,4-Dioxane-d8 | dioxane-d8 |
| Ethanol-d6 | ethanol-d6 |
| Methanol-d4 | cd3od |
| Methylene Chloride-d2 | cd2cl2 |
| Pyridine-d5 | pyridine-d5 |
| Tetrahydrofuran-d8 | thf-d8 |
| Toluene-d8 | toluene-d8 |
| Trifluoroacetic Acid-d | tfa-d |

核对对象为官方 Debian 13 安装包中的 `TNMRSolventTable::addDefaultSolvents()` 完整默认表构造函数，17 个溶剂项及一个 TMS 项。版本、官方下载地址、文件哈希、表定位及逐项名称见[核对元数据](mnova-default-solvents-17.0.1.json)。没有运行或安装 Mnova，也不分发其可执行资源。这里的完整性不包括用户自定义参考表或其他插件的枚举。溶剂扩展最初在 0.9.2 本机交付，随 0.10.0 正式发布到 GitHub。

## 参考值与条件

新增数据取自 [Eurisotop 官方 NMR Solvent Data Chart（2018，第 1 页）](https://www.eurisotop.com/sites/default/files/pdf/ressource_library/eurisotop_solvents_datachart_2018.pdf)，以 TMS 为参考，表述测定温度 295 K。只采用残余溶剂的 ¹H 与溶剂的 ¹³C 列，未将其他溶剂中的 HOD 水峰列加入定标目标。位点名称按结构和谱线类别标注；未明确编号的芳环信号、DMF 两组甲基使用 A/B 标识。

HFIP-d₂：残余次甲基氢 4.41 ppm、羟基氢 4.86 ppm；次甲基碳 68.07 ppm、CF₃ 碳 120.66 ppm。TFE-d₃：保留此前的 3.88 / 5.02 ppm 和 61.50 / 126.28 ppm。两者为不同溶剂、不同持久 ID，均与 TFA-d（三氟乙酸）区分。

原有参考线的 ID、ppm 与来源保留，旧工程中的定标记录继续携带当时的数值快照；不因扩表而重算。原有 11 种基础溶剂使用 Fulmer et al.（2010）表值，TFA-d 保留 CIL / Merck 来源。新增甲醇可交换氢与甲苯芳环位点逐线注明 Eurisotop 来源，因此同一溶剂可能含不同文献来源的位点，不宣称所有数值与 Mnova 完全相同。

可交换氢（OH、酸性 H、HDO）需确认当前样品条件适用。HFIP / TFE 的含氟多重峰需选择整组中心；¹³C 位点保留中心选择要求。温度、浓度、含水量、酸碱条件与参考方法可能改变峰位。

## 验证入口

- `bash test.sh`：目录完整性、名称解析、HFIP/TFE 区分、定标与保存及核心谱图处理回归。
- `bash test-solvents-ui.sh`：真实 SwiftUI 弹窗搜索、选择保持、教学状态与 TXT 简洁名称写入，分别覆盖深浅主题。
- `bash package-dmg.sh`：已有应用的 DMG 打包、挂载、版本、签名与逐文件一致性检查。
