# Sourced by both clients from their project root. Requires bash -euo pipefail.
xpin_source_revision() {
    local revision
    revision=$(git rev-parse --verify HEAD 2>/dev/null) || { echo unknown; return; }
    if [[ -n $(git status --porcelain --untracked-files=normal) ]]; then
        revision="$revision-dirty"
    fi
    printf '%s\n' "$revision"
}

xpin_prepare_dist() {
    if [[ -L dist.noindex || ( -e dist.noindex && ! -d dist.noindex ) ]]; then
        echo "dist.noindex 必须是本项目的真实目录" >&2
        return 1
    fi
    if [[ -L dist ]]; then
        if [[ $(readlink dist) != dist.noindex ]]; then
            echo "dist 已指向其他位置，保留原链接并停止构建" >&2
            return 1
        fi
        mkdir -p dist.noindex
    elif [[ -e dist ]]; then
        if [[ ! -d dist || -e dist.noindex ]]; then
            echo "无法安全迁移 dist，已保留现有文件" >&2
            return 1
        fi
        mv dist dist.noindex
        ln -s dist.noindex dist || { mv dist.noindex dist; return 1; }
    else
        mkdir -p dist.noindex
        ln -s dist.noindex dist
    fi
}

# A successful -u alone cannot detect a later asynchronous registration.
# Wait for the first registration, then verify removal. Never unregister /Applications.
xpin_check_registration() {
    local bundle="$1" registry="$2" tool="$3" deadline=$((SECONDS + 75)) seen=0
    local target="$(pwd -P)/dist.noindex/$bundle"
    [[ -d "$target" && ! -L "$target" && ! -L dist.noindex ]] || return 1
    while :; do
        "$tool" -dump | awk '/^path: / {sub(/^path: +/, ""); sub(/ \(0x[[:xdigit:]]+\)$/, ""); print}' > "$registry" || return 1
        if [[ ! -s "$registry" ]]; then
            echo "启动服务未返回应用路径，无法核实构建副本" >&2
            return 1
        fi
        if grep -Fxq "$target" "$registry"; then
            if (( SECONDS >= deadline && seen )); then
                echo "构建副本仍在系统登记中：$target" >&2
                return 1
            fi
            # A concurrent removal may produce -10814. Always recheck the actual state.
            "$tool" -u "$target" >/dev/null 2>&1 || true
            seen=1
        elif (( seen || SECONDS >= deadline )); then
            return 0
        fi
        sleep 4
    done
}
