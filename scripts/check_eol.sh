#!/bin/bash
# check_eol.sh —— 检查仓库内 tracked 文本文件的行尾符是否为 LF
#
# 用法:
#   scripts/check_eol.sh            # 检查；有问题退出码 1
#   scripts/check_eol.sh --fix      # 顺便清掉工作区的 CR（只改工作区，不提交）
#   scripts/check_eol.sh -q         # 安静模式：只输出问题，不打印统计
#
# 退出码: 0 = 干净   1 = 发现 CRLF   2 = 环境异常（不在 git 仓库 / 参数错误）
#
# 为什么需要这个脚本:
#   仓库已给文本类型锚定 `text eol=lf`，但**加了 text 属性后 `git diff` 会把
#   CRLF 归一化再比较** —— 磁盘上明明是 CRLF、diff 却显示「无差异」、status 干净。
#   判断磁盘真相只能看 `git ls-files --eol` 的 w/ 列（i/=index, w/=工作区）。
#   2026-12-05 归一仓库行尾符时正是踩了这个坑。
#
# 严重程度:
#   .sh 带 CR = 致命（bash 报 $'\r': command not found，定时任务直接失败）
#   其他 带 CR = 提示（Python/Go 能跑，但会污染未来的 diff）
#   i/crlf    = 仓库 blob 本身就是 CRLF（最麻烦，需要 renormalize 提交）

set -u

cd "$(dirname "$0")/.." || { echo "错误：无法进入仓库根目录"; exit 2; }
git rev-parse --git-dir >/dev/null 2>&1 || { echo "错误：当前目录不在 git 仓库内"; exit 2; }

FIX=0
QUIET=0
for arg in "$@"; do
    case "$arg" in
        -f|--fix)   FIX=1 ;;
        -q|--quiet) QUIET=1 ;;
        -h|--help)  sed -n '2,25p' "$0"; exit 0 ;;
        *)          echo "错误：未知参数 $arg（用 --help 看用法）"; exit 2 ;;
    esac
done

bad_fatal=()    # .sh 工作区带 CR
bad_warn=()     # 其他文件工作区带 CR
bad_index=()    # index/blob 本身是 CRLF
no_attr=()      # 带 CR 且该类型没锚定 eol 属性
total=0

while IFS= read -r line; do
    [ -z "$line" ] && continue
    # 格式: "i/lf<spaces>w/lf<spaces>attr/...<TAB>path"
    # 前三列用空格对齐，只有 path 前是制表符，所以先按 TAB 切，再按空白切前段
    left=${line%%$'\t'*}
    path=${line#*$'\t'}
    [ -z "${path:-}" ] && continue
    read -r idx wt _rest <<< "$left"
    case "$wt" in w/none) continue ;; esac      # 二进制，跳过
    total=$((total + 1))

    case "$idx" in i/crlf|i/mixed) bad_index+=("$path") ;; esac

    case "$wt" in
        w/crlf|w/mixed)
            case "$path" in
                *.sh|*.bash) bad_fatal+=("$path") ;;
                *)           bad_warn+=("$path") ;;
            esac
            # 该类型有没有锚定 eol=lf（只对出问题的文件查，开销可忽略）
            attr_eol=$(git check-attr eol -- "$path" | awk -F': ' '{print $NF}')
            [ "$attr_eol" != "lf" ] && no_attr+=("$path")
            ;;
    esac
done < <(git ls-files --eol)

problem=$(( ${#bad_fatal[@]} + ${#bad_warn[@]} + ${#bad_index[@]} ))

if [ "$problem" -eq 0 ]; then
    [ "$QUIET" -eq 0 ] && echo "OK  行尾符检查通过：$total 个 tracked 文本文件全部为 LF"
    exit 0
fi

echo "发现行尾符问题（共 $problem 处，检查了 $total 个文本文件）"
echo

if [ ${#bad_fatal[@]} -gt 0 ]; then
    echo "严重（.sh 带 CR，执行会失败）:"
    printf '  %s\n' "${bad_fatal[@]}"
    echo
fi

if [ ${#bad_warn[@]} -gt 0 ]; then
    echo "提示（可运行，但会污染 diff）:"
    printf '  %s\n' "${bad_warn[@]}"
    echo
fi

if [ ${#bad_index[@]} -gt 0 ]; then
    echo "仓库 blob 本身是 CRLF（需 git add --renormalize 提交一次）:"
    printf '  %s\n' "${bad_index[@]}"
    echo
fi

if [ ${#no_attr[@]} -gt 0 ]; then
    echo "以下类型未锚定 eol 属性，建议补进 .gitattributes:"
    printf '  %s\n' "${no_attr[@]}" | sed 's/.*\./  *./' | sort -u
    echo
fi

if [ "$FIX" -eq 1 ]; then
    n=0
    for f in "${bad_fatal[@]}" "${bad_warn[@]}"; do
        if [ -f "$f" ]; then
            sed -i 's/\r$//' "$f" && n=$((n + 1))
        fi
    done
    echo "已清理工作区 CR：$n 个文件"
    echo "请复核：git status --porcelain && git diff --ignore-cr-at-eol --numstat"
    exit 0
fi

cat <<'HINT'
怎么修:
  1) 只清工作区（最常见）:   scripts/check_eol.sh --fix
  2) 手工处理单个文件:       sed -i 's/\r$//' 文件
  3) blob 本身是 CRLF:       git add --renormalize . && git commit
  4) 复核零实质差异:         git diff --ignore-cr-at-eol --numstat
HINT
exit 1
