# scheduler.Dockerfile
FROM node:20-alpine

# Install supercronic (tiny, reliable cron for containers)
ARG SUPERCRONIC_VERSION=v0.2.29
ADD https://github.com/aptible/supercronic/releases/download/${SUPERCRONIC_VERSION}/supercronic-linux-amd64 /usr/local/bin/supercronic
RUN chmod +x /usr/local/bin/supercronic

WORKDIR /app

# Copy only package files first to leverage Docker layer cache
COPY package*.json ./
RUN npm ci --omit=dev

# Copy the rest of the app
COPY . .

# Logs directory inside container
RUN mkdir -p /app/logs

# Local timezone (optional, can override with env)
ENV TZ=Asia/Kolkata

# Run cron using our crontab file
CMD ["/usr/local/bin/supercronic", "-quiet", "/app/tools/crontab"]
