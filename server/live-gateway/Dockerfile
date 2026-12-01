FROM node:26.13.0-slim
WORKDIR /app/server/live-gateway
COPY server/live-gateway/package.json server/live-gateway/package-lock.json ./
RUN npm ci --ignore-scripts --omit=dev
COPY --chown=node:node server/live-gateway/*.mjs ./
COPY --chown=node:node supabase/functions /app/supabase/functions
USER node
ENV BIND_HOST=0.0.0.0 PORT=8080
EXPOSE 8080
CMD ["node", "journal-service-start.mjs"]
