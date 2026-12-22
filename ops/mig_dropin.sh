for u in parley-gateway parley-call parley-udid calljanitor proxy-portal; do
  d=/etc/systemd/system/$u.service.d
  [ -d $d ] && { echo "### $u drop-ins:"; for f in $d/*; do echo "-- $f"; sed -E 's/(SECRET|PASS|HASH|KEY|TOKEN)([A-Z_]*)=.*/\1\2=<masked>/' $f; done; }
done
echo done
