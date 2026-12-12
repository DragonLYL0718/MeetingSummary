# MeetingSummary

以项目为核心的开源会议录音、实时转录、翻译与 AI 总结应用，支持 macOS、Windows、Android 和网页。

An open-source, project-centric app for recording meetings, transcribing them in real time, translating, and summarizing with AI, on macOS, Windows, Android and the web.

## 功能

- **以项目为中心**：每个项目有自己的简介、总结 Prompt、模板、自定义词汇、说话人名字、语言、音频保留策略和一份「项目记忆」。
- **录音 + 实时转录**：自动识别语言（中英混说也可以），可选逐句实时翻译（原文译文对照，或只看译文），可以打标记、暂停。连接每 10 分钟自动续接，断网会缓存并重连。
- **录系统声音**：桌面版可以录麦克风、系统声音（线上会议里对方的声音），或两者混合。
- **安卓后台录音**：锁屏或切到别的 App 时继续录，通知栏会显示正在录音。
- **多语言**：界面内置中文和英文，跟随系统；也可以选任何其他语言，用你的 Gemini Key 翻译一次后缓存。转录语言和翻译目标语言可以用任何语言直接输入，比如「粤语」「Brazilian Portuguese」。
- **精修转录**：停止后用 Gemini Transcribe 处理整段音频，补上说话人和时间戳。
- **多段录音一起总结**：选中一段或几段（比如断线后重开的会议），结合录音时间、间隔、标记、项目记忆和模板生成总结，提取待办，引用时间点。
- **项目记忆**：每次总结后模型会建议补充或修改记忆，由你接受或忽略；记忆有版本历史，可以回滚，也可以在项目设置里直接编辑。
- **整理录音**：在首页开始的录音停止后再选项目，在项目页开始的直接存进该项目；录音可以随时移到别的项目或移出项目。
- **音频保留策略**：全局和每个项目都可以选「保留音频」「精修后删除」「只保留转录」。
- **多设备同步**：用你自己的 Firebase 项目同步项目、转录、总结、记忆和待办（音频不同步）。
- **自带 API Key**：Gemini API Key 只存在本机钥匙串里。

设计稿见 [Figma](https://www.figma.com/design/La19hlUs0buRazCRTcA2qX)，架构见 [docs/architecture.html](docs/architecture.html)。

## 下载

网页版直接打开 <https://meeting.rayleigh-lin.top> 就能用。推送到 `main` 或 `claude/flutter-app` 后，CI 把网页构建推到 `web-dist` 分支，Vercel 再从这个分支自动部署。

每次推送代码，[GitHub Actions](https://github.com/DragonLYL0718/MeetingSummary/actions/workflows/build.yml) 都会编译四个平台。打开最新一次成功的运行，在页面底部的 Artifacts 下载：

- `MeetingSummary-macos`：解压得到 MeetingSummary.app。没有签名，第一次打开要右键选「打开」。
- `MeetingSummary-windows`：解压后运行 `meeting_summary.exe`。
- `MeetingSummary-android`：`app-release.apk`，用调试证书签名，可以直接安装。
- `MeetingSummary-web`：静态网页，放到任何静态托管（比如 Firebase Hosting、GitHub Pages）即可。

## 运行

需要 Flutter 3.50 或更新版本。

```bash
cd app
flutter pub get
flutter run -d macos      # 或 windows、chrome、安卓设备 id
```

## 设置

### Gemini API Key

1. 打开 [Google AI Studio](https://aistudio.google.com/)，点「Get API key」创建一个 Key。
2. 在 App 的「设置 → 模型与 API Key」里粘贴，点「保存并验证」。

免费层的数据可能被 Google 用于改进产品；敏感会议请在 AI Studio 开通付费层。

默认模型：实时转录 `gemini-transcribe-live-1`，精修 `gemini-transcribe-1`，翻译 `gemini-3.5-flash-lite`，总结 `gemini-3.8-flash`，都可以在设置里改。

### 录系统声音

在首页「开始一段新录音」卡片的第一个选项里选「系统声音」或「麦克风 + 系统声音」。

- macOS 需要 13 或更新版本。第一次使用时系统会请求「录屏与系统录音」权限，允许后重启 App。
- Windows 录的是默认播放设备，耳机和扬声器都可以。
- 安卓和网页版只能录麦克风。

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
  audio/     麦克风和系统声音采集、混音、音频存储（桌面和安卓存 WAV 文件，网页存数据库）
  l10n/      界面文案（英文写在代码里，zh.dart 是中文）
  core/      数据模型、记忆合并、格式化
  data/      drift 数据库和仓库
  settings/  设置和钥匙串
  state/     Riverpod 状态：录音、后台任务、同步
  sync/      Firebase Auth 和 Firestore（REST）
  ui/        主题、通用组件、各页面
```

原生部分：macOS 系统声音在 `app/macos/Runner/SystemAudio.swift`，Windows 在 `app/windows/runner/system_audio.cpp`，安卓前台服务在 `app/android/app/src/main/kotlin/.../RecordingService.kt`。网页版的数据库用 `app/web/sqlite3.wasm`（来自 sqlite3.dart 3.9.3 发布）和 `app/web/drift_worker.js`（由 `app/tool/drift_worker.dart` 编译：`dart compile js -O4 tool/drift_worker.dart -o web/drift_worker.js`）。

## 目前的限制

- 音频以 WAV 存储，约 115 MB/小时；网页版存在浏览器里，清除网站数据会一起删掉。
- 精修时每 14 分钟一段（网页版 5 分钟），不同段之间的说话人编号不一定对应。
- 同步不包含音频文件；登录方式只有邮箱密码。
- 目前只接入了 Gemini。
- 安卓和网页版不能录系统声音。

## License

MIT
