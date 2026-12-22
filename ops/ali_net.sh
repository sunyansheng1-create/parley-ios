echo "== swap"; swapon --show; free -m | sed -n 2,3p
echo "== compose network"; grep -n -E 'networks|name:|driver' /opt/matrix/docker-compose.yml | head; docker network ls --format '{{.Name}}' | grep -i matrix
for n in $(docker network ls --format '{{.Name}}' | grep -i matrix); do docker network inspect $n --format '{{.Name}} gw={{range .IPAM.Config}}{{.Gateway}} {{.Subnet}}{{end}}'; done
echo "== jwt env"; docker inspect matrix-jwt-1 --format '{{range .Config.Env}}{{println .}}{{end}}' | grep -E 'LIVEKIT_URL|LK_JWT_PORT' 
echo "== livekit ports in compose"; grep -n -B2 -A14 'livekit:' /opt/matrix/docker-compose.yml | grep -E 'ports|:7|image|command' 
echo "== ufw"; ufw status 2>/dev/null | head -3
echo "== apt venv"; dpkg -l python3-venv 2>/dev/null | tail -1
