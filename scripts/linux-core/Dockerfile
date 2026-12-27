# swift:6.2 plus the C libraries that stand in for Apple's: SQLite, zlib, LZFSE and OpenSSL's SHA-256.
FROM swift:6.2
RUN apt-get update -qq \
 && apt-get install -y -qq --no-install-recommends libsqlite3-dev zlib1g-dev liblzfse-dev libssl-dev \
 && rm -rf /var/lib/apt/lists/*
