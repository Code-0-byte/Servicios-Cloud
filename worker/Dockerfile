FROM python:3.12-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY worker.py test_worker.py ./
RUN useradd --create-home aliso
USER aliso
CMD ["python", "-u", "worker.py"]
