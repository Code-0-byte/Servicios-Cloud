#!/usr/bin/env bash
# Acciones remotas para pruebas/fase1/validar-fase1.ps1.
# En aliso-datos: dup, malo, dlq, purgar-dlq, contar, redis.  En aliso-app: pasarela, logs.
set -euo pipefail
aws() { docker exec localstack awslocal "$@"; }
cola() { aws sqs get-queue-url --queue-name "$1" --query QueueUrl --output text; }
# Desde la Fase 2 el worker y la pasarela corren en Kubernetes; si no, en el Compose de la Fase 1.
k8s() { kubectl -n aliso get deploy worker >/dev/null 2>&1; }

case "$1" in
  dup)        # Reenvia el mensaje de un pedido existente (entrega duplicada).
    aws sqs send-message --queue-url "$(cola pedidos)" --query MessageId --output text \
      --message-body "{\"pedido_id\":\"$2\",\"fecha\":\"2026-12-06T00:00:00Z\",\"categoria\":\"hogar\",\"monto\":\"$3\"}" ;;
  malo)       aws sqs send-message --queue-url "$(cola pedidos)" --message-body "esto no es json" --query MessageId --output text ;;
  dlq)        aws sqs get-queue-attributes --queue-url "$(cola pedidos-dlq)" --attribute-names ApproximateNumberOfMessages \
                --query Attributes.ApproximateNumberOfMessages --output text ;;
  purgar-dlq) aws sqs purge-queue --queue-url "$(cola pedidos-dlq)" ;;
  contar)     aws dynamodb scan --table-name pedidos --filter-expression "pedido_id = :i" \
                --expression-attribute-values "{\":i\":{\"S\":\"$2\"}}" --query Count --output text ;;
  redis)      docker "$2" redis >/dev/null && docker inspect -f '{{.Name}} {{.State.Status}}' redis ;;
  pasarela)   if k8s; then  # pause = 0 replicas, unpause = 1
                kubectl -n aliso scale deploy pasarela --replicas="$([ "$2" = pause ] && echo 0 || echo 1)" >/dev/null
                kubectl -n aliso get deploy pasarela --no-headers
              else docker "$2" pasarela >/dev/null && docker inspect -f '{{.Name}} {{.State.Status}}' pasarela; fi ;;
  logs)       if k8s; then kubectl -n aliso logs deploy/worker --since-time="$2" 2>&1; else docker logs --since "$2" worker 2>&1; fi ;;
  hora)       date -u +%Y-%m-%dT%H:%M:%SZ ;;
  *)          echo "uso: $0 {dup ID MONTO|malo|dlq|purgar-dlq|contar ID|redis stop|start|pasarela pause|unpause|logs DESDE|hora}" >&2; exit 2 ;;
esac
