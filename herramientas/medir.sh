#!/bin/zsh
# Mide 10 s: CPU real del proceso, memoria y uso de GPU de todo el sistema. Uso: medir.sh [pid]
secs() { ps -o time= -p $1 | awk -F'[:]' '{print $(NF-1)*60+$NF}' }
[[ -n $1 ]] && a=$(secs $1)
g=0; for i in {1..10}; do sleep 1; u=$(ioreg -r -d1 -c IOAccelerator | grep -o '"Device Utilization %"=[0-9]*' | head -1 | cut -d= -f2); g=$((g+u)); done
echo "GPU del sistema: $((g/10)) %"
if [[ -n $1 ]]; then b=$(secs $1); echo "CPU: $(( (b-a)*10 )) % de un núcleo"; footprint $1 2>/dev/null | grep -m1 -i footprint; fi
