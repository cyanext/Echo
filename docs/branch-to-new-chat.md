# 分支到新聊天

聊到一半想换个方向试试，又不想丢掉前面的进度，可以从会话里任意一条回复分支出一个新聊天。新聊天只知道这条回复之前的内容，原会话不受影响。在最后一条回复上分支，就是换一个新会话接着聊。

用之前：装好回响 0.19.0 以上（[下载最新版](https://github.com/cyanext/Echo/releases/latest)，安装方法见 [README](../README.md#安装)），回响会给 Claude Code 和 Codex 装好 ech skill，没装上时运行 `ech install-skill`。

## 1. 复制命令

在回响里打开会话，鼠标停在想分支的那条回复上，下面会出现分支图标，提示「分支到新聊天」。

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="images/branch/1-hover-dark.png"><img src="images/branch/1-hover-light.png" width="100%" alt="鼠标停在回复上，下面出现分支图标，提示分支到新聊天"></picture></p>

点一下，命令就复制好了，这一行显示「✓ 已复制」和命令。复制前回响会先备份一次，刚聊完的回复也能读到。

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="images/branch/2-copied-dark.png"><img src="images/branch/2-copied-light.png" width="100%" alt="点了之后这一行显示已复制和命令 /ech context 7c41e2a9 1，后面是灰字新开会话粘贴发送"></picture></p>

## 2. 在新会话里粘贴发送

在 Claude Code 或 Codex 里新开一个会话，在哪个文件夹开都行。粘贴，后面接着写要做的事，发送。只粘贴不写也可以，AI 读完会说一句现在做到哪，等你吩咐。

<p align="center"><img src="images/branch/terminal.svg" width="100%" alt="新会话里粘贴 /ech context 7c41e2a9 12 并接着写改用 SQLite 存目录，AI 用 ech 读到那条回复为止的对话，从那里改用 SQLite 接着做"></p>

## 3. 从这里接着做

AI 用 ech 读到这条回复为止的对话：会话不长时整段给它，长会话给压缩摘要和最近的对话，更早的细节它会自己用 ech 查。它会像一直在这个会话里一样接着做。之后它再用 ech 查原会话，也看不到这条回复之后的内容。

## 在回响里看分支

新聊天备份后（点一次「立即备份」，或等下次自动备份），回响里会标出两边的关系：

- 原会话那条回复下面显示「1 个分支对话」，点开列出分支出去的新聊天，点一下就打开

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="images/branch/3-menu-dark.png"><img src="images/branch/3-menu-light.png" width="100%" alt="原会话那条回复下面显示 1 个分支对话，点开列出改用 SQLite 存目录"></picture></p>

- 新聊天的标题下面写「接自「原会话标题」第 N 轮」，点一下回到原会话那条回复

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="images/branch/4-new-dark.png"><img src="images/branch/4-new-light.png" width="100%" alt="新聊天改用 SQLite 存目录的标题下写着接自目录读写改造第 1 轮"></picture></p>

## 常见问题

**原会话在另一台电脑上，或者本机已经清理了，能分支吗？** 能。回响里有备份的会话都能分支。

**文件夹里的代码已经是之后改过的样子，怎么办？** 新聊天读到的是当时的对话，代码还是现在的。要从当时的代码重新来，跟 AI 说一声，它会在当时的提交上开一个 git 工作区。

**和 `/resume` 有什么不同？** `/resume` 打开原会话，整段重读，接着聊的内容也写进原会话。分支是一个新会话，从摘要和最近的对话读起，更省 Token，原会话一点不动。
