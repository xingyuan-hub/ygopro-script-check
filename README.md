# ygopro-script-check

在打开游戏之前，把 YGOPro Lua 卡脚本里的错找出来。

扫过官方卡池的 13719 个卡脚本，其中 **9 张**在调用引擎里根本不存在的函数。

![跑一遍的样子](screenshot.png)

## 能干嘛

把一张卡的 `initial_effect` 在假引擎里跑一遍，在**打开游戏之前**告诉你：

- 调了引擎里不存在的 `Duel.*` / `Card:*` / `Group:*` 方法
- 给 API 传了错误类型的参数（例如 `SetOperation(nil)`）
- 注册了效果却漏了 `SetType()`，或者 `SetCountLimit` 给了 0 / 负数
- 字段效果漏了 `SetRange()`，注册了也不生效
- 起动 / 快速 / 触发效果只写了一半（缺 `SetOperation()`）
- `EFFECT_CANNOT_TRIGGER` / `EFFECT_CANNOT_ACTIVATE` 忘了 `SetReset`，会整局生效
- 把「召唤成功」的触发点写成 `EVENT_SUMMON` / `EVENT_SPSUMMON`（应该用 `EVENT_*_SUCCESS`）
- 脚本语法错误、`initial_effect` 运行时报错

写卡的人多半遇到过这个场面：脚本改完、客户端一装、效果不亮、日志里一行红字，
但你不知道是哪一行。这个工具就是为了让这类问题提前出现。

## 怎么跑

### 依赖

- **Lua 5.3**
- 一份 YGOPro 目录：工具要从那里读 `script/constant.lua`、`script/utility.lua`、`script/procedure.lua`

### Windows 下，三步跑起来

**① 装 Lua 5.3**

去 <https://github.com/dyne/luabinaries/releases> 取 `lua53.exe` 和 `lua53.dll`，**两个文件放同一个目录**（例如 `C:\lua`）。
备用源：SourceForge 上 LuaBinaries 的「5.3.6 / Tools Executables / Win64」压缩包，解开就是这两个文件。

确认能跑：`C:\lua\lua53.exe -v`

> 别从 lua.org 下源码自己编——那里是 `.tar.gz` 源码包，Windows 上得先备好编译器，跟这个工具没关系。

**② 认清两个路径**

- `--root`：你的 YGOPro 安装目录，**也就是里面有 `script\` 文件夹的那一层**。工具要去这层读 `constant.lua` / `utility.lua` / `procedure.lua`，路径不对会直接报「required file not found」。
- `--paths`：你要检查的卡脚本目录，例如 `…\expansions\script`。多个目录用 `;` 隔开。

**③ 跑**

```bash
C:\lua\lua53.exe runner.lua --root D:\ygopro --paths D:\ygopro\expansions\script
```

第一次跑**大概率什么都不报**。真报了「方法不存在」，多半是那个方法在引擎里确实没有——官方卡池自己也踩过这个坑：13718 张卡里有 **9 张**在调用一个不存在的函数。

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

`support/known_methods.lua` 与 `support/known_duel_api.lua` 里是**方法名清单**，由正则从脚本目录机械提取，不含人工判断。

作用只有一个：减少误报——假引擎没实现的方法，名字在白名单里就不报「不存在」。

**这份名单是按官方卡池标定的。** 扫过官方 13719 个卡脚本，它们一共用到 **341** 个 `Card` / `Group` / `Effect` 方法名，这份名单覆盖其中 **340** 个；`Duel.*` 那份是 **205/205** 全覆盖。所以拿它去跑一个正常规模的卡库，**一般不需要动这两个文件**。

什么时候要动：你的脚本用到了官方卡池没用过的方法（更新版本的 API、别的分支的写法），会报「不存在」。那时候把那个名字按格式补进去就行，不必整份重生成。

一个真实例子：官方卡池里有 **9 张卡**在调用 `c:IsCardType(...)`，而真引擎（`ocgcore/libcard.cpp` 的注册表）里**根本没有这个方法**。跑上去它会被原样报出来——那不是误报，是真的会崩。

**整池实测**：拿这套东西把官方全部 **13718** 个卡脚本跑了一遍，**13695 个通过**，23 个报出来——其中 9 个在调不存在的函数、14 个效果注册了却没有 `SetOperation`、4 个把「召唤成功」的触发点写成了 `EVENT_SUMMON`。也就是说，**它报出来的基本都值得看一眼**。

## 让 AI 用它

它输出的是纯文本（也能 `--json` 导成文件），没有界面、没有服务端——可以直接交给 agent，让它自己跑、自己读、自己改。

一套跑通的接法写在 [docs/use-with-ai.md](docs/use-with-ai.md)：里面有**一段可以直接复制给 AI 的开场白**、它通常会怎么走、以及几个会卡住它的地方。

最要紧的一条在里面：**别让模型为了让检查通过而删掉效果**——检查过不了，通常是代码有问题，不是检查有问题。

## 哪里还不够好

说实话，它很小，边界很清楚：

1. **它不判定效果对不对。** 加载期回答不了这个问题，得靠真实对局。
2. **假引擎不是真引擎。** 它只提供加载期会触及的那部分对象和方法；筛选函数的返回结果取决于你在
   测试卡上填的字段，不代表对局里的真实情况。
3. **不读 cdb。** 脚本里按卡的类型 / 等级 / 种族分支的地方，假引擎只能拿你在用例里填的字段去算。
   （内置有一条「卡文里点名的卡有没有注册」的检查，它要读一张由 cdb 生成的映射表；仓库里不带这张表，
   所以默认不生效。想用就自己生成。）
4. **白名单得自己维护**（见上一节）。
5. **行为用例还是手写的。** 没有自动生成，也没有覆盖率统计。
6. **只覆盖加载期。** 连锁、时点、结算顺序一概不管。

**适合谁**：已经在写 YGOPro 卡脚本、被「红字但不知道错在哪」折腾过的人。
**不适合谁**：想要一个完整卡脚本测试框架的人——这个不是。

## License

MIT，全文见 [LICENSE](LICENSE)。
