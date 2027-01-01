#!/bin/zsh
# The app's own checks, and real runs with the engines that are inside the disk image.
set -uo pipefail
chmod +x tool/qai; Q=$PWD/tool/qai; export QAI_RESOURCES="$PWD/mn/Quantize AI.app/Contents/Resources"
$Q engines
$Q selftest > self.txt 2>&1; grep -v '^PASS' self.txt | head -20; echo "@@ selftest pass $(grep -c '^PASS' self.txt) fail $(grep -c '^FAIL' self.txt)"; grep -q '^FAIL' self.txt && exit 1
curl -fsSL -o s.gguf https://huggingface.co/bartowski/SmolLM2-135M-Instruct-GGUF/resolve/main/SmolLM2-135M-Instruct-f16.gguf || exit 1
LLAMA_ARG_DEVICE=none $Q run s.gguf --out w --steps Q8_0,Q5_K_M,Q4_K_M,IQ4_XS,Q2_K --budget 16 > r.txt 2>&1; c=$?; sed -n '/=== REPORT/,$p' r.txt; echo "@@ processor run exit $c"; [ $c = 0 ] || { tail -30 r.txt; exit 1; }
LLAMA_ARG_DEVICE=none $Q run s.gguf --out w --steps Q8_0,Q4_K_M --budget 16 2>&1 | grep -c kept | sed 's/^/@@ steps kept lines /'
B="$QAI_RESOURCES/bin"; M=$(ls w/**/*Q4_K_M*.gguf | head -1)
"$B/llama-server" -m $M --port 8123 -c 2048 -ngl 0 > srv.txt 2>&1 & P=$!
for i in {1..60}; do curl -fs http://127.0.0.1:8123/health >/dev/null && break; sleep 1; done
echo "@@ chat: $(curl -s http://127.0.0.1:8123/v1/chat/completions -H 'content-type: application/json' -d '{"messages":[{"role":"user","content":"What is the capital of France?"}],"max_tokens":24,"temperature":0}' | python3 -c 'import json,sys;print(json.load(sys.stdin)["choices"][0]["message"]["content"])')"
kill $P; wait $P 2>/dev/null
( "$B/llama-perplexity" -m $M -f "$QAI_RESOURCES/calibration.txt" -c 512 --chunks 2 -ngl 99 > gpu.txt 2>&1 & p=$!; ( sleep 240; kill -9 $p 2>/dev/null ) & wait $p; echo "@@ graphics chip run exit $?" ); grep -iE "using device|metal.*(name|error)|Final|failed" gpu.txt | head
"mo/Quantize AI.app/Contents/Resources/bin/llama-perplexity" -m $M -f "$QAI_RESOURCES/calibration.txt" -c 512 --chunks 2 -ngl 0 > oldp.txt 2>&1; echo "@@ the 1.6.1 engine on this Mac: exit $?"
true
