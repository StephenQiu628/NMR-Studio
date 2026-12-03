# 二维谱与结构归属：实现范围和验证

0.10.0，2026-12-04。构建、完整核心回归、主界面深浅主题/最小窗口/教学和八组二维交互检查均通过；已打包安装本机。只读仪器已处理的数据，不修改实验源文件。

## 支持范围

读取 Bruker 完整二维 `procs`、`proc2s`、`2rr`，F2 为列、F1 为行。实现 int32 / float64、大小端、XDIM 子块排列；强度只按 `procs` 的 `2^NC_proc` 缩放一次。坐标为 `OFFSET - i × SW_p / (SF × SI)`。拒绝截断、非有限值、尺寸不符、三维参数以及 STSI/STSR 部分保存。上限为1677万点、单轴32768点。原始 `ser` 需先在仪器软件处理。

实验类型来自 PULPROG：COSY、TOCSY、HSQC、HMQC、HMBC、NOESY、ROESY。识别名称不代表重新执行该脉冲序列的处理。未知实验保持未知；不根据文件名或“有第二核种”推断实验。样品根目录列出直接子实验，单独 1r 投影仍是一维数据。

绘制最大值池化的正负等高线；放大时按可见范围重建显示网格。拾峰使用完整矩阵，不从显示网格反推峰位。两轴投影取绝对强度最大值，不是面积积分。过于密集的等高线每种符号限制30万段以避免界面停顿。阈值以全谱最大绝对强度为基准。

二进制 `.nmrstudio2d` 工程保存完整矩阵、当前视窗、等高线设置、交叉峰、结构图片和关联；上限256 MB。写前验证，原子替换写入。不存在、坐标不一致的交叉峰关联不能保存。删除交叉峰同时移除相应关联，撤销一并恢复。一维 `.nmrstudio` 结构关联使用稳定谱图/峰ID，源峰变化或缺失时显示提示并保留归属快照。

结构图是人工标记与归属。支持 ChemDraw 可提供的标准 PDF/PNG/JPEG/TIFF 图像，PDF 只显示第一页；不解析 CDX/CDXML，不识别原子连接关系，不自动预测或验证结构。图片16 MB、8192边长和3200万像素限制。替换图片需要确认并清除旧图上的标记。

DEPT 是一维编辑碳谱。DEPT-45显示质子化碳、DEPT-90为CH；按通常约定，DEPT-135的CH/CH₃与CH₂反相。APT把CH/CH₃和C/CH₂分组，绝对符号需核对实验及处理。程序在用户确认之前不作碳型判断。通用DEPT脉冲名不擅自推断角度，普通13C也不自动成为DEPT。编辑谱禁止通用全正自动调相，仍可手动调整。负相位与缺峰不能独立证明分子结构。

## 验证入口与边界

- `bash test.sh`：二维矩阵子块、大小端、数值类型、坐标/缩放、损坏拒绝、投影隔离；正负选峰和缩放、保存重开、结构图片与关联、无效保存不覆盖；DEPT符号与工程兼容；一维归属保存/撤销/快照。保留全部既有一维回归。
- `.build/check --two-d-ui`：原生 AppKit 鼠标拾峰、拖框缩放及PNG/PDF导出，合成COSY/HSQC/NOESY的浅深主题。可以给 `NMRSTUDIO_2D_FIXTURE` 环境变量指定私有实测二维实验目录；源码不含该路径或数据。
- 结构格式测试用独立命名剪贴板，不更改用户系统剪贴板。验证标准图片/PDF解码及实际面板标记选中；未从用户 ChemDraw 文件实际复制。
- 私有实测样品包含1D ¹H（zg30）、1D ¹³C（zgpg）和二维¹H–¹³C HSQC（hsqcetgp），不是COSY。HSQC为1024 × 1024，F2范围 −3.723717853…16.09308 ppm，F1范围 −7.345030103…157.5062 ppm；原2rr的5个点、min/max、sum、sumAbs与独立NumPy计算一致，原文件SHA-256不变。
- 实测HSQC已完成浅深界面、原分辨率拾峰、框选、PNG/PDF检查。COSY/NOESY/DEPT目前只有合成测试；不外推为全部仪器版本、所有实际脉冲程序或完整Mnova兼容。

## 格式与实验依据

- [nmrglue 作者源码 bruker.py](https://github.com/jjhelmus/nmrglue/blob/master/nmrglue/fileio/bruker.py)：read_pdata、scale_pdata、reorder_submatrix，用于交叉核对格式；产品为独立 Swift 实现。
- [OpenReadout Bruker 格式](https://openreadout.github.io/openreadout/formats/bruker-nmr.html)：Bruker参数、存储与轴约定。
- [Bruker Basic 1D and 2D Experiments 手册](https://nmr.chem.ucsb.edu/docs/Bruker_NMR_Manuals/basic_1d_and_2d_experiments.pdf)：DEPT-45/90/135实验与相位关系。
