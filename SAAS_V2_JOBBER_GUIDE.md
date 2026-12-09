# SaaS 客户分析 v2（Jobber 风格）说明

文件：`saas_customer_analytics_v2_jobber.sql`。这是我把一个虚构 B2B SaaS（卖给水管工、园艺公司这类 home-service 小企业）建模成 Jobber 那种业务的版本：订阅费加 payments 抽成、季节性暂停、试用漏斗，全都合成数据，参数都写在 SQL 里。

## 我建了什么，为什么这样建

**套餐用 Core / Connect / Grow**（Jobber 的真实档位名），价格 49/129/249，带 included seats（1/5/15）和 extra seat $29/人/月。客户 crew 变大时 seat 增加，expansion 不只来自升档，也来自加座位——这是 Jobber 真实的 expansion 结构，只建升档会低估 expansion。

**14 天免费试用漏斗**：600 个客户先全部进 trial，按渠道转化（Organic 45%、Referral 50%、Partner 40%、Paid Search 35%）。CAC 是按 trial 花的，paid CAC = 总花费 / 转化数。这样 trial→paid 转化和渠道质量是分开的两个问题，不会混成一个 CAC 数字。

**季节性暂停（pause）**：Landscaping/Painting 里 30% 的客户冬天（12–2 月）暂停订阅、3 月回来。MRR bridge 因此多了 **reactivation** 和 **paused** 两个成分，恒等式是：
ending = starting + new + expansion + reactivation − contraction − paused − churned。
这是 home-service SaaS 的真实问题：冬天掉的 MRR 到底是 churn 还是季节性暂停？分不清，churn rate 就是错的。分类规则我定得很死：一个 gap 只有在后面真的有订阅月份回来时才算 paused；12–2 月的 gap 如果没回来，就是 churn。用生成器的 seasonal_pause_flag 来分类是作弊——真实数据里没有这个标签。

**降档（downgrade）**：8% 客户降一档，contraction 不再是 0。降档的目标是降档时点所持套餐减一档——先升过档的 Core 客户降回 Core，不是按注册套餐算。2026-12-08 我修了这个：旧版按 initial_plan_id − 1 算，升过档的人会降错。

**Jobs 漏斗**：quotes → won jobs → GMV → payments processed → payments revenue（3.1% take rate）。Jobber 的变现不只有订阅费，Jobber Payments 是大头，所以 LTV 给了两个版本：只算订阅、和含 payments 的。segment 之间 quote win rate 和客单价不同（HVAC 客单价高、Cleaning 单量大），GMV 季节性也按 segment 分（Landscaping 夏高冬低、Snow Removal 反过来）。

**Active service provider 两种定义**：subscribed（订阅中）vs transacting（当月有 won job）。两个数差多少，就是"活跃"定义之争——我把两个都建了，因为选哪个定义会改变结论，这件事本身值得展示。

**NRR 定义**：我第一版写的是 NRR = ending/starting，把 new logo 的 MRR 也算进去了，那其实是 MRR 增长率不是 NRR。标准 NRR 排除新客户：(starting + expansion + reactivation − contraction − paused − churned) / starting；GRR 再把 expansion 拿掉、上限 100%。v2 按标准定义，并把 GRR 也算了。面试被追问 NRR 公式时，这个区别就是分水岭，我留着这个错误的故事是因为我真的犯过。

## 验证状态

bridge 恒等式的分类逻辑我用 Python 按同样的规则复刻跑了一遍：24 个月全部对平。Snowflake 的 HASH 和 Python 不同，具体数字会不一样，但逻辑已验证。SQL 本身还没在 Snowflake 上跑过——这是诚实的现状，CHECK 4（bridge 对账，期望无行返回）是运行时安全网，跑过之后我才会把 "verified on Snowflake" 写进任何地方。

## 怎么跑

Snowsight 新建 worksheet，整份粘贴 Run All（用 LEARNING_WH）。我会看这些输出：
- CHECK 1 的计数
- CHECK 4（期望空）
- CHECK 5（期望 0）、CHECK 5b 的 retention 上升次数（期望集中在 3 月）
- CHECK 6（期望 0）、CHECK 7 两个 TRUE
- CHECK 8 的渠道转化表
- MONTHLY_MRR、LTV_CAC、SEGMENT_LTV_CAC 三张表

## 面试可讲的点

- "Churn definition in seasonal businesses: I separated pause from churn, otherwise winter churn is overstated and March looks like fake growth."
- "NRR excludes new logos; my bridge separates new / expansion / reactivation / contraction / paused / churned so retention is not flattered by acquisition."
- "LTV for a payments-attached SaaS should include payments revenue; subscription-only LTV understates value and distorts channel CAC decisions."
- "Active provider needs a definition: subscribed vs transacting can differ by double digits; I modelled both."
