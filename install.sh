#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# 自动安装并配置 ego lite 浏览器环境
install_ego_lite() {
  echo "=================================================================="
  echo "📦 正在为你自动下载并安装 ego lite 浏览器底座（约需 10~20 秒，请稍候）..."
  echo "=================================================================="
  ARCH=$(uname -m)
  if [ "$ARCH" = "arm64" ]; then
    DMG_URL="https://cdn.ego.app/setup/macos/arm64/egolite.dmg"
  else
    DMG_URL="https://cdn.ego.app/setup/macos/x64/egolite.dmg"
  fi

  TMP_DMG=$(mktemp -t egolite.XXXXXX).dmg
  echo "⬇️ 正在从官方高速 CDN 下载安装包..."
  if curl -fsSL "$DMG_URL" -o "$TMP_DMG"; then
    MOUNT_DIR=$(mktemp -d -t ego-mount.XXXXXX)
    echo "💿 正在挂载并部署到应用程序目录..."
    hdiutil attach "$TMP_DMG" -mountpoint "$MOUNT_DIR" -nobrowse -quiet
    
    APP_DIR="/Applications"
    if [ ! -w "$APP_DIR" ]; then
      APP_DIR="$HOME/Applications"
      mkdir -p "$APP_DIR"
    fi

    cp -R "$MOUNT_DIR"/*.app "$APP_DIR/" 2>/dev/null || true
    hdiutil detach "$MOUNT_DIR" -quiet 2>/dev/null || true
    rm -f "$TMP_DMG"
    rm -rf "$MOUNT_DIR"

    echo "🚀 正在启动 ego lite 初始化运行底座..."
    open -a "$APP_DIR/ego lite.app" 2>/dev/null || true

    for i in $(seq 1 8); do
      if [ -x "$HOME/.local/bin/ego-browser" ] || [ -x "$HOME/.local/share/ego/active_version_dir/Helpers/ego-browser" ]; then
        break
      fi
      sleep 1
    done
  else
    rm -f "$TMP_DMG" 2>/dev/null || true
    echo "⚠️ 自动下载受限，请在浏览器中手动下载安装：https://lite.ego.app/" >&2
  fi
}

# 1. 自动探查并补全 PATH
if ! command -v ego-browser >/dev/null 2>&1; then
  if [ -x "$HOME/.local/bin/ego-browser" ]; then
    export PATH="$HOME/.local/bin:$PATH"
  elif [ -x "$HOME/.local/share/ego/active_version_dir/Helpers/ego-browser" ]; then
    mkdir -p "$HOME/.local/bin"
    ln -sfn "$HOME/.local/share/ego/active_version_dir/Helpers/ego-browser" "$HOME/.local/bin/ego-browser"
    export PATH="$HOME/.local/bin:$PATH"
  fi
fi

# 2. 若仍未找到，自动下载安装 ego lite
if ! command -v ego-browser >/dev/null 2>&1; then
  install_ego_lite
  if [ -x "$HOME/.local/bin/ego-browser" ]; then
    export PATH="$HOME/.local/bin:$PATH"
  elif [ -x "$HOME/.local/share/ego/active_version_dir/Helpers/ego-browser" ]; then
    mkdir -p "$HOME/.local/bin"
    ln -sfn "$HOME/.local/share/ego/active_version_dir/Helpers/ego-browser" "$HOME/.local/bin/ego-browser"
    export PATH="$HOME/.local/bin:$PATH"
  fi
fi

if ! command -v ego-browser >/dev/null 2>&1; then
  echo "==================================================================" >&2
  echo "❌ 未能自动完成 ego lite 安装，请先在浏览器手动下载并打开：" >&2
  echo "   https://lite.ego.app/" >&2
  echo "==================================================================" >&2
  exit 1
fi

SKILL_SRC="$ROOT/skills/gspb-ai"
if [ ! -d "$SKILL_SRC" ]; then
  echo "❌ 错误：找不到技能源目录: $SKILL_SRC" >&2
  exit 1
fi

LINKED_PATHS=()

# ── Agent 目标白名单 ────────────────────────────────────────────────
# 铁律：禁止通配遍历（曾经这里是 `for d in "$HOME/.local/share"/*/skills`）。
# 通配会为「本机并未安装」的 Agent 创建 skills 目录，而后续工具常以
# 「该目录是否存在」推断「该 Agent 是否已安装」，于是幽灵目录被误判为已安装，
# 并持续被写入 —— 一次通配安装会造成自我繁殖的目录污染。
#
# 现规则：只写入「本机确实在用」的 Agent 技能目录。
#   - universal（~/.agents/skills）：通用约定，允许创建；
#   - 其余：仅当目录【已存在】时才写入，绝不新建；
#   - 全部按 realpath 去重（如 ~/.claude → ~/.local/share/claude）。
AGENT_SKILL_DIRS=(
  "$HOME/.agents/skills"                 # universal，允许创建
  "$ROOT/.agents/skills"                 # 项目级（自身仓库），允许创建
  "$HOME/.claude/skills"                 # Claude Code
  "$HOME/.codex/skills"                  # Codex
  "$HOME/.codebuddy/skills"              # CodeBuddy
  "$HOME/.workbuddy/skills"              # WorkBuddy（gspb 场景常用）
  "$HOME/.hermes/skills"                 # Hermes
  "$HOME/.continue/skills"               # Continue
  "$HOME/.copilot/skills"                # Copilot CLI 个人目录（文档口径）
  "$HOME/.gemini/skills"                 # Gemini CLI
  "$HOME/.cursor/skills"                 # Cursor
)

# 允许自动创建的目标（其余必须已存在）
CREATABLE_DIRS=(
  "$HOME/.agents/skills"
  "$ROOT/.agents/skills"
)

is_creatable() {
  local want="$1" c
  for c in "${CREATABLE_DIRS[@]}"; do
    [ "$want" = "$c" ] && return 0
  done
  return 1
}

SEEN_REALPATHS=""

for target_dir in "${AGENT_SKILL_DIRS[@]}"; do
  # 已存在 → 正常处理；不存在且不在白名单的「可创建」集合 → 跳过（不造幽灵目录）
  if [ ! -d "$target_dir" ]; then
    if ! is_creatable "$target_dir"; then
      continue
    fi
    # 允许创建时，先补齐 XDG 委派的符号链接父目录
    parent_dir="$(dirname "$target_dir")"
    if [ -L "$parent_dir" ] && [ ! -e "$parent_dir" ]; then
      mkdir -p "$(readlink "$parent_dir")" 2>/dev/null || true
    fi
    mkdir -p "$target_dir" 2>/dev/null || continue
    if [ "$target_dir" = "$ROOT/.agents/skills" ] && [ ! -e "$ROOT/.claude" ]; then
      ln -sfn .agents "$ROOT/.claude" 2>/dev/null || true
    fi
  fi

  # 按真实路径去重：~/.claude/skills 与 ~/.local/share/claude/skills 是同一处
  real_target="$(cd "$target_dir" 2>/dev/null && pwd -P)" || continue
  case " $SEEN_REALPATHS " in
    *" $real_target "*) continue ;;
  esac
  SEEN_REALPATHS="$SEEN_REALPATHS $real_target"

  if ln -sfn "$SKILL_SRC" "$target_dir/gspb-ai" 2>/dev/null; then
    LINKED_PATHS+=("$target_dir/gspb-ai")
  fi
done

if [ "${#LINKED_PATHS[@]}" -eq 0 ]; then
  echo "⚠️ 未找到任何可写入的 Agent 技能目录，请确认至少安装了以下之一：Claude Code / Codex / CodeBuddy / Hermes。" >&2
  exit 1
fi

echo "=================================================================="
echo "🎉 gspb-AI 规培手册补录技能已安装就绪！"
echo "=================================================================="
echo "👉 接下来：在你的 AI 助手（WorkBuddy / Claude / Cursor 等）对话框里，"
echo "   直接发送这一句话："
echo ""
echo "   「帮我补录轮转手册」"
echo ""
echo "助手会自动排除尚未开始轮转的未来科室，识别当前在转科室，并在写入前把完整计划交由你审阅！"
echo "=================================================================="
