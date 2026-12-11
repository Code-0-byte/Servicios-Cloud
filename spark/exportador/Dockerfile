FROM python:3.12-slim
RUN pip install --no-cache-dir "boto3>=1.34,<2"
WORKDIR /app
COPY exportar.py generar_lote.py ./
CMD ["python", "-u", "exportar.py"]
