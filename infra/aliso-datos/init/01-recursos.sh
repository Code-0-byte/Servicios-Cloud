#!/bin/bash
# Crea los recursos del contrato del pedido.
# LocalStack lo ejecuta al quedar listo; awslocal ya viene en la imagen.
set -euo pipefail

awslocal sqs create-queue --queue-name pedidos-dlq >/dev/null
dlq_url=$(awslocal sqs get-queue-url --queue-name pedidos-dlq --query QueueUrl --output text)
dlq_arn=$(awslocal sqs get-queue-attributes --queue-url "$dlq_url" --attribute-names QueueArn --query Attributes.QueueArn --output text)

# Tras 5 recepciones sin borrar, SQS mueve el mensaje a pedidos-dlq.
# VisibilityTimeout de 5 s: un mensaje no borrado vuelve pronto a la cola.
awslocal sqs create-queue --queue-name pedidos --attributes "{\"VisibilityTimeout\":\"5\",\"RedrivePolicy\":\"{\\\"deadLetterTargetArn\\\":\\\"$dlq_arn\\\",\\\"maxReceiveCount\\\":\\\"5\\\"}\"}" >/dev/null

awslocal dynamodb create-table --table-name pedidos \
  --attribute-definitions AttributeName=pedido_id,AttributeType=S \
  --key-schema AttributeName=pedido_id,KeyType=HASH \
  --billing-mode PAY_PER_REQUEST >/dev/null

echo "Recursos listos: colas pedidos y pedidos-dlq, tabla pedidos"
