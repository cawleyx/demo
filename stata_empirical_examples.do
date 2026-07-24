/****************************************************************************************
 Stata 经济学实证研究常用代码案例
 ---------------------------------------------------------------------------------------
 用途：提供可直接改写的 do-file 模板，覆盖经济学实证论文中常见的数据清洗、
       描述统计、OLS、固定效应、DID、事件研究、工具变量、倾向得分匹配、
       分位数回归、面板 Logit、稳健性检验与导出结果。

 使用方法：
   1. 将本文件复制为你的项目 do-file。
   2. 把路径、变量名、数据集名称替换为自己的内容。
   3. 从上到下逐段运行；不需要的模型段落可以注释掉。

 说明：
   - Stata 注释：* 单行注释；// 行尾注释；/* ... */ 多行注释。
   - 本文件以“模板 + 注释”为主，部分命令需要用户先安装外部包。
****************************************************************************************/

*==============================================================================*
* 0. 环境设置与常用外部包
*==============================================================================*

clear all                 // 清空内存中的数据和矩阵
set more off              // 运行长输出时不暂停
set linesize 120          // 日志输出每行宽度
version 17                // 指定 Stata 版本，便于复现；可按你的版本修改

* 设置工作目录：请改成你的项目路径
cd "D:/your_project"

* 建议保存日志，便于复查运行结果
capture log close
log using "output/logs/empirical_examples.log", replace text

* 常用外部包安装；capture 防止重复安装时报错
capture which reghdfe
if _rc ssc install reghdfe, replace

capture which ftools
if _rc ssc install ftools, replace

capture which esttab
if _rc ssc install estout, replace

capture which winsor2
if _rc ssc install winsor2, replace

capture which psmatch2
if _rc ssc install psmatch2, replace

capture which coefplot
if _rc ssc install coefplot, replace

capture which ppmlhdfe
if _rc ssc install ppmlhdfe, replace

*==============================================================================*
* 1. 导入、保存与合并数据
*==============================================================================*

* 1.1 导入 Excel 数据
import excel "data/raw/firm_panel.xlsx", sheet("Sheet1") firstrow clear
save "data/processed/firm_panel_raw.dta", replace

* 1.2 导入 CSV 数据
import delimited "data/raw/macro_data.csv", clear encoding("UTF-8")
save "data/processed/macro_data.dta", replace

* 1.3 合并数据：企业-年份面板数据与年份层面的宏观数据合并
use "data/processed/firm_panel_raw.dta", clear
merge m:1 year using "data/processed/macro_data.dta"
tab _merge                // 检查匹配情况
keep if _merge == 3       // 仅保留成功匹配的样本；视研究需要调整
drop _merge
save "data/processed/analysis_sample.dta", replace

*==============================================================================*
* 2. 数据清洗与变量构造
*==============================================================================*

use "data/processed/analysis_sample.dta", clear

* 2.1 检查数据结构
codebook firm_id year revenue assets profit employees
summarize revenue assets profit employees, detail
misstable summarize revenue assets profit employees

* 2.2 处理重复值：企业-年份应该唯一
duplicates report firm_id year
duplicates tag firm_id year, gen(dup_tag)
browse if dup_tag > 0
* 如确认重复观测应删除，可使用以下命令；谨慎执行
* duplicates drop firm_id year, force

drop dup_tag

* 2.3 生成常用经济变量
* 生成变量前建议检查原始变量单位，例如“万元”“百万元”或“元”。
gen ln_assets = ln(assets) if assets > 0          // 企业规模：总资产取对数
gen ln_revenue = ln(revenue) if revenue > 0       // 营业收入取对数
gen roa = profit / assets if assets > 0           // 资产收益率
gen labor_prod = revenue / employees if employees > 0  // 劳动生产率
gen ln_labor_prod = ln(labor_prod) if labor_prod > 0

* 2.4 生成处理组、政策后变量与 DID 交互项
* 示例：treated 表示是否属于政策试点地区/行业；政策自 2015 年开始
gen post = year >= 2015 if !missing(year)
gen did = treated * post
label var treated "处理组"
label var post "政策后"
label var did "处理组 × 政策后"

* 2.5 缩尾处理：降低极端值影响；通常对连续变量按 1% 和 99% 缩尾
winsor2 roa ln_assets ln_revenue ln_labor_prod leverage, cuts(1 99) replace

* 2.6 设置面板数据格式
xtset firm_id year

save "data/processed/analysis_sample_clean.dta", replace

*==============================================================================*
* 3. 描述性统计、相关系数与图形
*==============================================================================*

use "data/processed/analysis_sample_clean.dta", clear

* 3.1 描述性统计
summarize roa did treated post ln_assets leverage ln_labor_prod
summarize roa did treated post ln_assets leverage ln_labor_prod, detail

* 导出描述性统计表
estpost summarize roa did treated post ln_assets leverage ln_labor_prod
esttab using "output/tables/descriptive_stats.rtf", replace ///
    cells("count mean sd min p50 max") ///
    title("描述性统计") nonumber nomtitle

* 3.2 相关系数矩阵
pwcorr roa did treated post ln_assets leverage ln_labor_prod, sig star(0.05)

* 3.3 简单趋势图：处理组与控制组的平均结果变量变化
preserve
collapse (mean) roa, by(year treated)
twoway ///
    (line roa year if treated == 1, lcolor(navy) lpattern(solid)) ///
    (line roa year if treated == 0, lcolor(maroon) lpattern(dash)), ///
    legend(order(1 "处理组" 2 "控制组")) ///
    xline(2015, lpattern(shortdash) lcolor(gs8)) ///
    title("处理组与控制组 ROA 均值趋势") ///
    ytitle("平均 ROA") xtitle("年份")
graph export "output/figures/roa_trend.png", replace
restore

*==============================================================================*
* 4. 基准 OLS 回归
*==============================================================================*

* 4.1 普通 OLS，使用稳健标准误
reg roa did ln_assets leverage ln_labor_prod, vce(robust)
estimates store ols_robust

* 4.2 按企业聚类标准误；面板数据中常见
reg roa did ln_assets leverage ln_labor_prod, vce(cluster firm_id)
estimates store ols_cluster

* 4.3 加入年份固定效应和行业固定效应
reg roa did ln_assets leverage ln_labor_prod i.year i.industry, vce(cluster firm_id)
estimates store ols_fe

* 导出回归结果
esttab ols_robust ols_cluster ols_fe using "output/tables/ols_results.rtf", replace ///
    b(%9.4f) se(%9.4f) star(* 0.10 ** 0.05 *** 0.01) ///
    stats(N r2, labels("观测值" "R-squared")) ///
    title("OLS 回归结果")

*==============================================================================*
* 5. 双向固定效应模型：企业固定效应 + 年份固定效应
*==============================================================================*

* 方法一：xtreg，吸收企业固定效应，并加入年份虚拟变量
xtreg roa did ln_assets leverage ln_labor_prod i.year, fe vce(cluster firm_id)
estimates store twfe_xtreg

* 方法二：reghdfe，同时吸收多维固定效应，适合大样本
reghdfe roa did ln_assets leverage ln_labor_prod, absorb(firm_id year) vce(cluster firm_id)
estimates store twfe_reghdfe

esttab twfe_xtreg twfe_reghdfe using "output/tables/twfe_results.rtf", replace ///
    b(%9.4f) se(%9.4f) star(* 0.10 ** 0.05 *** 0.01) ///
    stats(N r2_a, labels("观测值" "调整后 R-squared")) ///
    title("双向固定效应回归")

*==============================================================================*
* 6. DID 平行趋势与动态效应：事件研究法
*==============================================================================*

* 假设每个处理组企业的政策发生年份为 policy_year，控制组缺失。
* 事件时间 event_time = 当前年份 - 政策发生年份。
gen event_time = year - policy_year if treated == 1
replace event_time = -1 if treated == 0          // 控制组放入基准期，便于构造虚拟变量

* 将过早与过晚年份合并，避免每个事件期样本过少
replace event_time = -5 if event_time <= -5
replace event_time = 5 if event_time >= 5 & !missing(event_time)

* 生成事件期虚拟变量；以 -1 期作为基准组，不进入回归
forvalues k = -5/5 {
    local varname = cond(`k' < 0, "event_m" + string(abs(`k')), "event_p" + string(`k'))
    gen `varname' = (event_time == `k')
    replace `varname' = 0 if missing(`varname')
}

drop event_m1                 // 删除政策前一期作为基准期

reghdfe roa event_m5 event_m4 event_m3 event_m2 ///
    event_p0 event_p1 event_p2 event_p3 event_p4 event_p5 ///
    ln_assets leverage ln_labor_prod, absorb(firm_id year) vce(cluster firm_id)
estimates store event_study

* 绘制动态效应系数图
coefplot event_study, ///
    keep(event_m5 event_m4 event_m3 event_m2 event_p0 event_p1 event_p2 event_p3 event_p4 event_p5) ///
    vertical yline(0, lpattern(dash)) xline(4.5, lpattern(shortdash)) ///
    title("DID 动态效应与平行趋势检验") ///
    ytitle("估计系数") xtitle("相对政策年份")
graph export "output/figures/event_study.png", replace

*==============================================================================*
* 7. 工具变量回归：2SLS
*==============================================================================*

* 示例：endog_x 是内生解释变量，iv_z 是工具变量。
* 第一阶段：检查工具变量相关性
reg endog_x iv_z ln_assets leverage ln_labor_prod i.year i.industry, vce(cluster firm_id)

* 第二阶段：ivregress 2sls
ivregress 2sls roa (endog_x = iv_z) ln_assets leverage ln_labor_prod i.year i.industry, ///
    vce(cluster firm_id)
estimates store iv_2sls

* 弱工具变量、过度识别等诊断；根据模型是否恰好识别而定
estat firststage
estat endogenous
* estat overid  // 仅当工具变量数量多于内生变量数量时适用

*==============================================================================*
* 8. 倾向得分匹配 PSM + DID
*==============================================================================*

* 使用政策前变量估计进入处理组的概率；请确保协变量不受政策影响。
preserve
keep if year < 2015
bysort firm_id: keep if _n == 1
logit treated ln_assets leverage ln_labor_prod roa
predict pscore, pr

* 最近邻匹配；common 表示共同支撑区域
psmatch2 treated ln_assets leverage ln_labor_prod roa, outcome(roa) neighbor(1) common logit

* 保存匹配成功企业 ID
keep if _weight > 0 | treated == 1
keep firm_id
duplicates drop
save "data/processed/matched_firms.dta", replace
restore

* 在匹配样本上重新估计 DID
merge m:1 firm_id using "data/processed/matched_firms.dta", keep(match) nogen
reghdfe roa did ln_assets leverage ln_labor_prod, absorb(firm_id year) vce(cluster firm_id)
estimates store psm_did

*==============================================================================*
* 9. 其他常用模型案例
*==============================================================================*

* 9.1 分位数回归：考察解释变量对结果变量不同分位点的影响
qreg roa did ln_assets leverage ln_labor_prod i.year i.industry, quantile(0.50)
estimates store qreg_p50

* 9.2 面板 Logit：因变量为二元变量，例如 default 是否违约
xtlogit default did ln_assets leverage ln_labor_prod i.year, fe
estimates store xtlogit_fe

* 9.3 泊松模型：因变量为非负计数变量，例如 patent_count 专利数量
ppmlhdfe patent_count did ln_assets leverage ln_labor_prod, absorb(firm_id year) vce(cluster firm_id)
estimates store ppml

*==============================================================================*
* 10. 稳健性检验与异质性分析
*==============================================================================*

* 10.1 替换因变量
reghdfe ln_labor_prod did ln_assets leverage, absorb(firm_id year) vce(cluster firm_id)
estimates store robust_y

* 10.2 改变缩尾水平后重新估计
use "data/processed/analysis_sample.dta", clear
winsor2 roa ln_assets leverage ln_labor_prod, cuts(5 95) replace
xtset firm_id year
reghdfe roa did ln_assets leverage ln_labor_prod, absorb(firm_id year) vce(cluster firm_id)
estimates store robust_winsor

* 10.3 安慰剂检验：假设政策提前两年发生
use "data/processed/analysis_sample_clean.dta", clear
gen placebo_post = year >= 2013
gen placebo_did = treated * placebo_post
reghdfe roa placebo_did ln_assets leverage ln_labor_prod, absorb(firm_id year) vce(cluster firm_id)
estimates store placebo

* 10.4 异质性分析：按企业规模中位数分组
summarize ln_assets, detail
gen large_firm = ln_assets >= r(p50) if !missing(ln_assets)

reghdfe roa did ln_assets leverage ln_labor_prod if large_firm == 1, ///
    absorb(firm_id year) vce(cluster firm_id)
estimates store large

reghdfe roa did ln_assets leverage ln_labor_prod if large_firm == 0, ///
    absorb(firm_id year) vce(cluster firm_id)
estimates store small

esttab twfe_reghdfe psm_did robust_y robust_winsor placebo large small ///
    using "output/tables/robustness_results.rtf", replace ///
    b(%9.4f) se(%9.4f) star(* 0.10 ** 0.05 *** 0.01) ///
    stats(N r2_a, labels("观测值" "调整后 R-squared")) ///
    title("稳健性与异质性分析")

*==============================================================================*
* 11. 常用循环、宏与批量回归
*==============================================================================*

* 11.1 使用局部宏管理变量列表
local ylist roa ln_labor_prod
local controls ln_assets leverage

foreach y of local ylist {
    reghdfe `y' did `controls', absorb(firm_id year) vce(cluster firm_id)
    estimates store model_`y'
}

esttab model_roa model_ln_labor_prod using "output/tables/batch_models.rtf", replace ///
    b(%9.4f) se(%9.4f) star(* 0.10 ** 0.05 *** 0.01)

* 11.2 按行业循环估计
levelsof industry, local(industry_list)
foreach ind of local industry_list {
    reghdfe roa did ln_assets leverage ln_labor_prod if industry == `ind', ///
        absorb(firm_id year) vce(cluster firm_id)
    estimates store industry_`ind'
}

*==============================================================================*
* 12. 复现性与收尾
*==============================================================================*

* 保存最终分析样本
save "data/processed/analysis_sample_final.dta", replace

* 关闭日志
log close

/****************************************************************************************
 学习建议：
   - 先理解研究设计：识别假设比命令本身更重要。
   - 每次回归前检查样本数量、缺失值和变量定义。
   - DID 研究应重点报告处理组与控制组构造、平行趋势、聚类标准误和稳健性检验。
   - 不要机械套用代码；应结合数据结构和经济学机制修改模型。
****************************************************************************************/
