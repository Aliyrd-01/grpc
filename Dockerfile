# gRPC Test Automation - Docker Image
# Build context expected at postman/grpc.

FROM mcr.microsoft.com/powershell:7.4-alpine-3.20

ARG KUBECTL_VERSION=v1.30.2
ARG GRPCURL_VERSION=1.9.1

# Runtime dependencies + tools (with retries for unstable network/mirrors)
RUN set -eux; \
    for i in 1 2 3 4 5; do \
      apk add --no-cache curl tar gzip ca-certificates && break; \
      echo "apk add failed (attempt $i), retrying..."; \
      sleep 5; \
    done; \
    curl --fail --show-error --silent --location --retry 5 --retry-all-errors --retry-delay 3 \
      "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl" \
      -o /usr/local/bin/kubectl; \
    chmod +x /usr/local/bin/kubectl; \
    curl --fail --show-error --silent --location --retry 5 --retry-all-errors --retry-delay 3 \
      "https://github.com/fullstorydev/grpcurl/releases/download/v${GRPCURL_VERSION}/grpcurl_${GRPCURL_VERSION}_linux_x86_64.tar.gz" \
      -o /tmp/grpcurl.tgz; \
    tar -xzf /tmp/grpcurl.tgz -C /usr/local/bin; \
    chmod +x /usr/local/bin/grpcurl; \
    rm -f /tmp/grpcurl.tgz

WORKDIR /app

# Copy test script and proto files used by the runner
COPY grpc-test-automation.ps1 /app/grpc-test-automation.ps1
COPY protos/ /app/protos/

ENV CI_PROJECT_DIR=/app
ENV ARTIFACTS_DIR=/artifacts
ENV PATH="/usr/local/bin:${PATH}"

RUN echo '#!/bin/sh' > /entrypoint.sh && \
    echo 'set -e' >> /entrypoint.sh && \
    echo '' >> /entrypoint.sh && \
    echo 'mkdir -p "$ARTIFACTS_DIR"' >> /entrypoint.sh && \
    echo '' >> /entrypoint.sh && \
    echo 'if [ -n "$KUBECONFIG_DATA" ]; then' >> /entrypoint.sh && \
    echo '  mkdir -p /root/.kube' >> /entrypoint.sh && \
    echo '  echo "$KUBECONFIG_DATA" | base64 -d > /root/.kube/config' >> /entrypoint.sh && \
    echo '  chmod 600 /root/.kube/config' >> /entrypoint.sh && \
    echo '  export KUBECONFIG=/root/.kube/config' >> /entrypoint.sh && \
    echo '  echo "Kubeconfig created from KUBECONFIG_DATA"' >> /entrypoint.sh && \
    echo 'elif [ -f /kube/config ]; then' >> /entrypoint.sh && \
    echo '  export KUBECONFIG=/kube/config' >> /entrypoint.sh && \
    echo '  echo "Using mounted kubeconfig: /kube/config"' >> /entrypoint.sh && \
    echo 'fi' >> /entrypoint.sh && \
    echo '' >> /entrypoint.sh && \
    echo 'if [ -n "$KUBE_CONTEXT" ]; then' >> /entrypoint.sh && \
    echo '  kubectl config use-context "$KUBE_CONTEXT"' >> /entrypoint.sh && \
    echo '  echo "Kubernetes context set to: $KUBE_CONTEXT"' >> /entrypoint.sh && \
    echo 'fi' >> /entrypoint.sh && \
    echo '' >> /entrypoint.sh && \
    echo 'set +e' >> /entrypoint.sh && \
    echo 'pwsh -NoProfile -File /app/grpc-test-automation.ps1' >> /entrypoint.sh && \
    echo 'exit_code=$?' >> /entrypoint.sh && \
    echo 'set -e' >> /entrypoint.sh && \
    echo '' >> /entrypoint.sh && \
    echo 'if [ -f /app/grpc-test-results.log ]; then' >> /entrypoint.sh && \
    echo '  cp /app/grpc-test-results.log "$ARTIFACTS_DIR/"' >> /entrypoint.sh && \
    echo 'fi' >> /entrypoint.sh && \
    echo '' >> /entrypoint.sh && \
    echo 'if [ -f /app/test-results.xml ]; then' >> /entrypoint.sh && \
    echo '  cp /app/test-results.xml "$ARTIFACTS_DIR/"' >> /entrypoint.sh && \
    echo 'fi' >> /entrypoint.sh && \
    echo '' >> /entrypoint.sh && \
    echo 'exit $exit_code' >> /entrypoint.sh && \
    chmod +x /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]
