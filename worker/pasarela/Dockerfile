FROM python:3.12-slim
WORKDIR /app
RUN pip install --no-cache-dir "flask>=3,<4" "gunicorn>=22"
COPY app.py .
RUN useradd --create-home aliso
USER aliso
EXPOSE 5001
CMD ["gunicorn", "--bind", "0.0.0.0:5001", "--workers", "1", "app:app"]
