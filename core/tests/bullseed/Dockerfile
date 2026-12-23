FROM node:22-slim
WORKDIR /seed
COPY package.json ./
RUN npm install --omit=dev --no-audit --no-fund
COPY seed.js ./
CMD ["node", "seed.js"]
