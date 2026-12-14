# يُبنى مرة واحدة (يحتاج إنترنت أو مرآة pip)، ثم يعمل دون إنترنت
FROM python:3.12-slim
RUN pip install --no-cache-dir requests
COPY scripts/archiver.py /app/archiver.py
CMD ["python", "-u", "/app/archiver.py"]
