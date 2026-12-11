#!/bin/bash
# 对比服务器和本地 prompt 的 md5
APP=/opt/artex
cd "$APP" || exit 1
P=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' config.json | head -1)
export PGPASSWORD="$P"

echo "=== 服务器上的 prompt 指纹 ==="
for k in worker worker.intranet exploit planner pentest; do
  R=$(psql -h 127.0.0.1 -U artex -d artex -t -A -c \
    "select md5(p.template_text) || '|' || length(p.template_text) || '|' || p.version
     from agents a join agent_prompts p on p.id=a.current_prompt_id where a.key='$k'" 2>/dev/null)
  H=$(echo "$R" | cut -d'|' -f1)
  L=$(echo "$R" | cut -d'|' -f2)
  V=$(echo "$R" | cut -d'|' -f3)
  printf "  %-16s %s  %s 字符  v%s\n" "$k" "$H" "$L" "$V"
done

echo
echo "=== 和本地比（本地的值从 D:\\ARTEX 导出）==="
cat <<'EXPECT'
  worker           77ddd0b9125c655f6d458b085597c75f  4335 字符
  worker.intranet  a870d1177ad519dd87923338c6e6a966  4772 字符
  exploit          f84613665e4402c811f7bfea0ac1c3cd  8347 字符
  planner          01015f01120cc43fdb46c833c7514162  5805 字符
  pentest          9438bc7cea930a676802e0aa8111537c  5856 字符
EXPECT

echo
echo "=== 逐项对比 ==="
declare -A WANT=(
  [worker]="77ddd0b9125c655f6d458b085597c75f|4335"
  [worker.intranet]="a870d1177ad519dd87923338c6e6a966|4772"
  [exploit]="f84613665e4402c811f7bfea0ac1c3cd|8347"
  [planner]="01015f01120cc43fdb46c833c7514162|5805"
  [pentest]="9438bc7cea930a676802e0aa8111537c|5856"
)
for k in worker worker.intranet exploit planner pentest; do
  R=$(psql -h 127.0.0.1 -U artex -d artex -t -A -c \
    "select md5(p.template_text) || '|' || length(p.template_text)
     from agents a join agent_prompts p on p.id=a.current_prompt_id where a.key='$k'" 2>/dev/null)
  if [ "$R" = "${WANT[$k]}" ]; then
    printf "  ✓ %-16s 完全一致\n" "$k"
  else
    printf "  ✗ %-16s 不一致\n      服务器: %s\n      本地  : %s\n" "$k" "$R" "${WANT[$k]}"
  fi
done
