# ygopro-script-check

给 YGOPro / EDOPro 的 Lua 卡脚本做**加载期检查**的最小工具。

## 能干嘛

把一张卡的 `initial_effect` 在假引擎里跑一遍，在**打开游戏之前**告诉你：

- 调了引擎里不存在的 `Duel.*` / `Card:*` / `Group:*` 方法
- 给 API 传了错误类型的参数（例如 `SetOperation(nil)`）
- 触发效果 / 起动效果 / 快速效果注册了，却漏了 `description`
- `EFFECT_CANNOT_TRIGGER` 忘了 `SetReset`，会整局生效
- 脚本语法错误、`initial_effect` 运行时报错

写卡的人多半遇到过这个场面：脚本改完、客户端一装、效果不亮、日志里一行红字，
但你不知道是哪一行。这个工具就是为了让这类问题提前出现。

## 怎么跑

### 依赖

- **Lua 5.3**
- 一份 YGOPro 目录：工具要从那里读 `script/constant.lua`、`script/utility.lua`、`script/procedure.lua`

### 一条命令

```bash
lua53 runner.lua --root /path/to/ygopro --paths /path/to/your/script
```

`--root` 指 YGOPro 安装目录，`--paths` 指你要检查的卡脚本目录，多个用 `;` 分隔。

### 参数

```
--root <dir>          YGOPro 目录（必须）
--paths <a;b>        要扫描的脚本目录
--manifest <file>    「<卡号>\t<绝对路径>」清单，给了就不扫目录
--cases <dir>        行为用例目录（默认 <脚本目录>/examples）
--deep              额外用空对局状态调一次 target / condition
--smoke             额外调一次 operation（冒烟，只回答「会不会炸」）
--json <file>        机器可读结果
--junit <file>       JUnit XML
--strict            把 warning 当 failure
--quiet / --verbose 输出详细程度
--max-errors <n>    连着失败 n 个就停（0 = 不停）
```

### 文件结构

```
runner.lua                  入口
support/mock.lua            假引擎（对象模型 + 注册 API）
support/known_methods.lua   方法名清单（机械提取，见下）
support/known_duel_api.lua  Duel.* 方法名清单
examples/script/            一张示例卡
examples/cases/             它的行为用例
```

跑示例：

```bash
lua53 runner.lua --root /path/to/ygopro --paths examples/script --cases examples/cases
```

应该看到 `[PASS] 99900001` 和 `1 passed`。

### 那两份白名单

`support/known_methods.lua` 与 `support/known_duel_api.lua` 里是**本项目作者自己的脚本**
出现过的方法名，由正则从脚本目录机械提取，不含人工判断。

作用只有一个：减少误报——假引擎没实现的方法，名字在白名单里就不报「不存在」。

**换成你自己的卡库时，这两份要重新生成**，否则会看到一屏误报。做法很简单：把你脚本里
用到的 `xxx:yyy(` 和 `Duel.xxx(` 抽出来，写成同样的 Lua 表。

## 哪里还不够好

说实话，它很小，边界很清楚：

1. **它不判定效果对不对。** 加载期回答不了这个问题，得靠真实对局。
2. **假引擎不是真引擎。** 它只提供加载期会触及的那部分对象和方法；筛选函数的返回结果取决于你在
   测试卡上填的字段，不代表对局里的真实情况。
3. **不读 cdb。** 想按卡的类型 / 等级分支的脚本，得在用例里显式指定。
4. **白名单得自己维护**（见上一节）。
5. **行为用例还是手写的。** 没有自动生成，也没有覆盖率统计。
6. **只覆盖加载期。** 连锁、时点、结算顺序一概不管。

**适合谁**：已经在写 YGOPro 卡脚本、被「红字但不知道错在哪」折腾过的人。
**不适合谁**：想要一个完整卡脚本测试框架的人——这个不是。

## License

MIT
