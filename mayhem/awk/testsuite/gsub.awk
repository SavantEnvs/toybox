BEGIN{FS=","; OFS="-"}{gsub(/[aeiou]/,"_"); $1=$1; print length($0), $0; if (match($0,/[0-9]+/)) print RSTART, RLENGTH}
