# MeetingSummary

以项目为核心的开源会议录音、实时转录、翻译与 AI 总结应用，计划支持 Windows、macOS、Android 和网页。

An open-source, project-centric app for recording meetings, transcribing them in real time, translating, and summarizing with AI. Targets Windows, macOS, Android and the web.

## 状态

架构方案阶段，见 [docs/architecture.html](docs/architecture.html)。

## 计划中的技术栈

- 客户端：Flutter（Windows / macOS / Android / Web）
- 本地数据库：SQLite（drift），本地优先
- 同步：Firebase（Auth + Firestore，经 REST 接口，四个平台统一），本机 SQLite 为主存储
- 转录：Gemini Transcribe Live 1（实时）+ Gemini Transcribe 1（精修），服务商可替换
- 总结与翻译：Gemini，支持 OpenAI 兼容接口和 Anthropic
- API key 由用户自己在设置中填写，仅保存在本机
