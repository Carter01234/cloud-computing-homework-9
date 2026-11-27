# Container image for the Homework 9 web server.
# Built by Cloud Build (see deploy.sh), so it is always built for linux/amd64,
# which is what the GKE nodes run (a local `docker build` on an M-series Mac
# would produce an arm64 image that the nodes cannot run).
FROM python:3.12-slim

# Unbuffered output so log lines reach `kubectl logs` / Cloud Logging right away
ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PORT=8080

WORKDIR /app

# Install the libraries first so this layer is cached when only the code changes
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY file-server.py .

# Don't run as root inside the container
RUN useradd --create-home --uid 10001 appuser
USER appuser

EXPOSE 8080
CMD ["python", "file-server.py"]
