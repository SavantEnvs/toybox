{s+=$2; c[$1]++} END{for(k in c) print k, c[k]; printf "%d %s\n", s, toupper(substr("total",1,3))}
