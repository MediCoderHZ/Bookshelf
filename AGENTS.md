# Bookshelf 本机协作约定

- 用户要求日常开发、体验只使用一个应用入口，不再打开多个验证版本。
- 固定安装路径：`~/Applications/Bookshelf.app`；固定 Bundle Identifier：`io.github.medicoderhz.bookshelf`；中英文界面均使用固定名称“Bookshelf”。
- 更新本机应用使用 `bash scripts/install-local.sh`，或用 `--app` 安装已经编译验证的 Release 产物。该脚本不启动应用；通过正常应用操作退出当前实例、安装后再打开这个固定入口。
- 不再为普通界面验证创建新的验证 Bundle Identifier、另一个书库或新的运行副本。自动测试使用现有测试工具与临时数据；不要在用户正式书库中自动添加验证样本。
- 不删除或重新初始化现有书库。迁移或合并数据前先备份，在副本上校验完整性与关联关系，成功后再交付；备份与个人数据放在 Git 忽略的 `work/`，不得提交或上传。
- 本机临时签名与正式 Developer ID 分发分开；本机安装不代表已经签名公证或发布。

## 已编码的规则

| 规则 | 执行 |
| --- | --- |
| 已经删掉的、只复述下一行代码的注释不能再出现 | `scripts/check-restated-comments.py`，由 `scripts/verify-project.sh` 和 `scripts/build-release.sh` 调用 |
| 不要在 `Archive/` 以外提交 Finder 编号副本（文件名形如 `File 2.swift`） | `scripts/check-numbered-copies.py`，由 `scripts/verify-project.sh` 和 `scripts/build-release.sh` 调用 |
| ISBN 是否为同一版本只由 `ISBN.identity` 判断，分隔符只写在 `ISBN.separators` | `scripts/check-isbn-owner.py`，由 `scripts/verify-project.sh` 和 `scripts/build-release.sh` 调用 |
| 视图经 Application 命令写库；App 与 Views 以外不导入 SwiftUI；Translation 不导入 SwiftData；新的应用 Swift 文件进入 Xcode Sources；视图使用窗口的 UndoManager | `scripts/check-architecture.py` |
