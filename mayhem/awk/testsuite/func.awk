function f(n){return n<2?n:f(n-1)+f(n-2)} BEGIN{RS=""; for(i=0;i<10;i++) printf "%d ", f(i); print sprintf("%5.2f", 3.14159)} {print NR, NF}
