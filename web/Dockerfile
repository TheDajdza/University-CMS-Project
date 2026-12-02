# Local demonstration web interface for the University CMS database.
FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
WORKDIR /app

COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app.py .
COPY templates ./templates

# Run without root privileges.
RUN useradd --system --uid 10001 --no-create-home cmsweb
USER cmsweb

EXPOSE 8080
CMD ["python", "app.py"]
