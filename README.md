# MeetingSummary

以项目为核心的开源会议录音、实时转录、翻译与 AI 总结应用，支持 macOS、Android，之后支持 Windows 和网页。

An open-source, project-centric app for recording meetings, transcribing them in real time, translating, and summarizing with AI. macOS and Android first; Windows and the web next.

## 功能

- **以项目为中心**：每个项目有自己的简介、总结 Prompt、模板、自定义词汇、说话人名字、语言、音频保留策略和一份「项目记忆」。
- **录音 + 实时转录**：自动识别语言（中英混说也可以），可选逐句实时翻译，可以打标记、暂停。连接每 10 分钟自动续接，断网会缓存并重连。
- **精修转录**：停止后用 Gemini Transcribe 处理整段音频，补上说话人和时间戳。
- **多段录音一起总结**：选中一段或几段（比如断线后重开的会议），结合录音时间、间隔、标记、项目记忆和模板生成总结，提取待办，引用时间点。
- **项目记忆**：每次总结后模型会建议补充或修改记忆，由你接受或忽略；记忆有版本历史，可以回滚，也可以在项目设置里直接编辑。
- **整理录音**：在首页开始的录音停止后再选项目，在项目页开始的直接存进该项目；录音可以随时移到别的项目或移出项目。
- **音频保留策略**：全局和每个项目都可以选「保留音频」「精修后删除」「只保留转录」。
- **多设备同步**：用你自己的 Firebase 项目同步项目、转录、总结、记忆和待办（音频不同步）。
- **自带 API Key**：Gemini API Key 只存在本机钥匙串里。

设计稿见 [Figma](https://www.figma.com/design/La19hlUs0buRazCRTcA2qX)，架构见 [docs/architecture.html](docs/architecture.html)。

## 运行

需要 Flutter 3.50 或更新版本。

```bash
cd app
flutter pub get
flutter run -d macos
```

安卓：`flutter run -d <设备 id>`（需要 Android SDK）。

## 设置

### Gemini API Key

1. 打开 [Google AI Studio](https://aistudio.google.com/)，点「Get API key」创建一个 Key。
2. 在 App 的「设置 → 模型与 API Key」里粘贴，点「保存并验证」。

免费层的数据可能被 Google 用于改进产品；敏感会议请在 AI Studio 开通付费层。

默认模型：实时转录 `gemini-transcribe-live-1`，精修 `gemini-transcribe-1`，翻译 `gemini-3.5-flash-lite`，总结 `gemini-3.8-flash`，都可以在设置里改。

### 同步（可选）

1. 在 [Firebase 控制台](https://console.firebase.google.com/) 新建项目（免费的 Spark 方案即可）。
2. Authentication → 登录方法 → 启用「电子邮件/密码」。
3. Firestore Database → 创建数据库，然后在「规则」里粘贴 [firebase/firestore.rules](firebase/firestore.rules) 并发布。
4. 项目设置 → 常规：复制「Web API 密钥」和「项目 ID」。
5. 在 App 的「设置 → 账号与同步」里填入，用邮箱注册或登录。每台设备登录同一个账号即可同步。

## 代码结构

```
app/lib/
  ai/        Gemini 客户端、实时转录、翻译、精修、总结
  audio/     麦克风采集、WAV 读写和切分
  core/      数据模型、记忆合并、格式化
  data/      drift 数据库和仓库
  settings/  设置和钥匙串
  state/     Riverpod 状态：录音、后台任务、同步
  sync/      Firebase Auth 和 Firestore（REST）
  ui/        主题、通用组件、各页面
```

## 目前的限制

- 只录麦克风，还不能录系统声音（线上会议对方的声音需要外放）。
- 安卓锁屏后录音可能被系统暂停，还没有做前台服务。
- 音频以 WAV 存储，约 115 MB/小时。
- 精修时每 14 分钟一段，不同段之间的说话人编号不一定对应。
- 同步不包含音频文件；登录方式只有邮箱密码。
- 目前只接入了 Gemini。
- Windows 和网页版还没有测试。

## License

MIT
