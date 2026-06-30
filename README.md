# RcloneBack
一个基于 rclone 的轻量级 Shell 备份脚本管理工具

## 功能

- 使用 `zip` 压缩本地目录
- 使用 `rclone` 上传到远端存储
- 自动检查远端备份份数并删除多余备份
- 使用系统原生 `crontab` 调度任务
- 使用 `/opt/back/*.sh` 管理多个备份目标
- 支持中文备份名
- 支持按项目内相对路径忽略文件或目录

## 安装和首次运行

使用 `wget` 下载管理脚本并执行：

```sh
wget -O backup.sh https://raw.githubusercontent.com/Yeqingky/RcloneBack/main/backup.sh
bash backup.sh
```

首次运行会自动完成：

1. 安装依赖：`zip`、`unzip`、`rclone`
2. 创建配置目录：`/opt/back`
3. 从 GitHub 拉取示例配置到：`/opt/back/example.sh`
4. 初始化全局时区配置：`/opt/back/.rcloneback.conf`

时区初始化时会先打印可用 IANA 时区列表，并按当前 UTC 偏移合并显示。直接回车默认使用：

```text
Asia/Shanghai
```

## 目录约定

备份任务脚本统一放在：

```text
/opt/back/
```

示例：

```text
/opt/back/blog.sh
/opt/back/image.sh
```

`example.sh` 和 `.开头` 的隐藏脚本不会进入任务管理列表。

## 任务脚本

复制示例脚本：

```sh
cp /opt/back/example.sh /opt/back/blog.sh
```

编辑变量：

```sh
BACKUP_NAME="博客"                     # 备份名称，可使用中文，例如 博客
SOURCE_DIR="/www/wwwroot/blog"        # 需要备份的本地目录
RCLONE_REMOTE="remote:backup/blog"    # rclone 远端目录
KEEP_COUNT=14                         # 远端保留份数，默认每天一次时约保留 14 天

EXCLUDE_PATTERNS=(                    # 忽略规则，路径相对于 SOURCE_DIR，可留空或整段注释
  "test.txt"                          # 忽略项目内单个文件
  "test/*"                            # 忽略项目内整个目录
  "*.txt"                             # 忽略指定后缀文件
)
```

`EXCLUDE_PATTERNS` 可以留空：

```sh
EXCLUDE_PATTERNS=()
```

也可以整段注释掉。

## 备份命名

备份文件名格式：

```text
name_2026_10_1_10_0.zip
```

其中 `name` 来自 `BACKUP_NAME`，时间使用全局配置文件中的 IANA 时区。

## 任务管理

运行：

```sh
bash backup.sh
```

菜单：

```text
1. 打开任务配置
2. 删除任务
3. 添加任务
4. 查看任务列表
0. 退出
```

菜单、添加任务、删除任务均使用上下键选择，按 Enter 确认，按 `q` 返回。

## 添加任务

添加任务时只显示：

- `/opt/back/` 中存在的 `.sh` 脚本
- 忽略 `example.sh`
- 忽略 `.开头` 的隐藏脚本
- 忽略已经添加到 `crontab` 的脚本

常用执行频率：

```text
24小时一次，24:00（默认）
12小时一次，12:00 / 24:00
3天一次，24:00
7天一次，24:00
自定义 cron
```

默认策略是每天 00:00 执行一次，远端保留 14 份，约保留最近 14 天备份。

## 删除任务

删除任务只会移除 `crontab` 中的计划任务，不会删除 `/opt/back/*.sh` 脚本文件。

删除列表只显示：

- `crontab` 中由 RcloneBack 添加的任务
- 对应脚本仍然存在于 `/opt/back/` 的任务

## 查看任务列表

任务列表包含：

```text
状态    任务名    脚本文件    备份目录
```

排序规则：

1. 已添加在前，未添加在后
2. 同状态按脚本文件名排序

## 查看日志

通过 `backup.sh` 添加到 `crontab` 的任务会自动写入日志：

```text
/opt/back/logs/
```

日志按脚本文件名和日期保存，例如：

```text
/opt/back/logs/blog_2026_10_01.log
```

自动日志默认保留 30 天。每次计划任务运行结束后，会自动删除同一任务 30 天以前的日志文件。

查看最近日志：

```sh
ls -lt /opt/back/logs/
```

查看某个任务当天日志：

```sh
tail -n 100 /opt/back/logs/blog_$(date +%Y_%m_%d).log
```

实时查看：

```sh
tail -f /opt/back/logs/blog_$(date +%Y_%m_%d).log
```

日志中会包含：

- 备份任务名
- 本地备份目录
- 本地压缩包路径
- rclone 版本信息
- rclone 上传信息
- 远端保留份数检查结果
- 本次变更统计：新增、修改、删除

示例：

```text
本次变更统计: 新增 1，修改 0，删除 1
```
