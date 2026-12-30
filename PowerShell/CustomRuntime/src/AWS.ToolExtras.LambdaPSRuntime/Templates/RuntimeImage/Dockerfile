# PowerShell runtime image for AWS Lambda (also the base of a container-per-function image)
# ---------------------------------------------------------------------------
# Based on the AWSLabs aws-lambda-powershell-runtime bootstrap, laid out as a runtime
# image: the bootstrap, runtime.ps1, pwsh and the helper modules under /var/runtime,
# rather than in a provided.al2023 layer (/opt), which a customer-managed runtime reserves.
#
# pwsh comes from one of two final stages, chosen with PWSH_SOURCE:
#   tarball (the default, and every arm64 or two-architecture build): the official release
#     tarball, verified against a SHA256 pinned in the module, with Microsoft's ICU libraries
#     next to it. Every RUN step is in the 'stage' stage, which runs on the build host's own
#     platform, and the final stage only copies, so building a runtime image for the other
#     architecture needs no emulator. Steps appended below it still run on the target platform.
#   rpm (a single x86_64 build, which Build-LambdaPSRuntimeImage selects): the Microsoft
#     GPG-signed RPM (provenance + dependency resolution), trusted only when the signing key
#     has the fingerprint pinned below. Its RUN steps run on linux/amd64.
#
# The image is built as one Docker v2 Schema 2 manifest per architecture
# (--provenance=false + oci-mediatypes=false; see Build-LambdaPSRuntimeImage).
ARG PWSH_VERSION=__PWSH_VERSION__
ARG PWSH_X64_SHA256=__PWSH_X64_SHA256__
ARG PWSH_ARM64_SHA256=__PWSH_ARM64_SHA256__
ARG ICU_VERSION=__ICU_VERSION__
ARG ICU_X64_SHA256=__ICU_X64_SHA256__
ARG ICU_ARM64_SHA256=__ICU_ARM64_SHA256__
ARG PWSH_SOURCE=tarball
# The fingerprint of Microsoft's package signing key ("Microsoft (Release signing)"), which signs
# the RPM and the repository metadata.
ARG MICROSOFT_GPG_FINGERPRINT=BC528686B50D79E339D3721CEB3E94ADBE1229CF

# 1. On the build host's platform: fetch the target architecture's pwsh and ICU libraries, and
#    precompile the LambdaContext assembly (a cold-start optimisation: it moves the ~1.7s Roslyn
#    compile off the cold-start path). The DLL is IL, so the host's build of the same pwsh release
#    compiles it for either architecture. TARGETARCH and BUILDARCH are set by BuildKit; the
#    legacy builder leaves them empty and cannot build this file anyway (COPY --chmod).
FROM --platform=$BUILDPLATFORM public.ecr.aws/lambda/provided:al2023 AS stage
ARG PWSH_VERSION
ARG PWSH_X64_SHA256
ARG PWSH_ARM64_SHA256
ARG ICU_VERSION
ARG ICU_X64_SHA256
ARG ICU_ARM64_SHA256
ARG TARGETARCH
ARG BUILDARCH
RUN dnf install -y tar gzip unzip && dnf clean all
RUN set -eu; \
    get() { \
        case "$1" in x64) sum="$PWSH_X64_SHA256" ;; arm64) sum="$PWSH_ARM64_SHA256" ;; esac; \
        case "$sum" in \
            [0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]*) ;; \
            *) echo "No pinned SHA256 for the pwsh ${PWSH_VERSION} $1 tarball; cannot build from the tarball. Build linux/amd64 with --build-arg PWSH_SOURCE=rpm, as Build-LambdaPSRuntimeImage -Architecture x86_64 does, or use a pwsh release with a pinned SHA256." >&2; exit 1 ;; \
        esac; \
        curl -sSLf --retry __DOWNLOAD_RETRY_COUNT__ --retry-delay __DOWNLOAD_RETRY_DELAY__ --connect-timeout __DOWNLOAD_CONNECT_TIMEOUT__ --max-time __DOWNLOAD_OPERATION_TIMEOUT__ -o /tmp/pwsh.tar.gz \
            "__PWSH_RELEASE_URL__/v${PWSH_VERSION}/powershell-${PWSH_VERSION}-linux-$1.tar.gz"; \
        echo "$sum  /tmp/pwsh.tar.gz" | sha256sum -c -; \
        mkdir -p "$2"; tar -xzf /tmp/pwsh.tar.gz -C "$2"; rm -f /tmp/pwsh.tar.gz; chmod +x "$2/pwsh"; \
    }; \
    case "${TARGETARCH:-}" in \
        amd64) t=x64; icu="$ICU_X64_SHA256" ;; \
        arm64) t=arm64; icu="$ICU_ARM64_SHA256" ;; \
        '') echo "TARGETARCH is not set, so this is not a BuildKit build, which this Dockerfile needs (COPY --chmod). Build it with Build-LambdaPSRuntimeImage, or docker buildx build --platform linux/amd64 or linux/arm64." >&2; exit 1 ;; \
        *) echo "Unsupported architecture '$TARGETARCH'; build for linux/amd64 or linux/arm64." >&2; exit 1 ;; \
    esac; \
    case "$BUILDARCH" in amd64) h=x64 ;; arm64) h=arm64 ;; *) echo "Unsupported build host architecture '$BUILDARCH'." >&2; exit 1 ;; esac; \
    get "$t" /out/powershell; \
    id="microsoft.icu.icu4c.runtime.linux-$t"; \
    curl -sSLf --retry __DOWNLOAD_RETRY_COUNT__ --retry-delay __DOWNLOAD_RETRY_DELAY__ --connect-timeout __DOWNLOAD_CONNECT_TIMEOUT__ --max-time __DOWNLOAD_OPERATION_TIMEOUT__ -o /tmp/icu.nupkg \
        "__ICU_PACKAGE_URL__/$id/$ICU_VERSION/$id.$ICU_VERSION.nupkg"; \
    echo "$icu  /tmp/icu.nupkg" | sha256sum -c -; \
    unzip -j -o /tmp/icu.nupkg "runtimes/linux-$t/native/*" -d /out/powershell; rm -f /tmp/icu.nupkg; \
    if [ "$h" = "$t" ]; then ln -s /out/powershell /hostpwsh; else get "$h" /hostpwsh; fi
COPY PowerShellLambdaContext.cs /src/PowerShellLambdaContext.cs
RUN DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1 /hostpwsh/pwsh -noprofile -c \
      "Add-Type -TypeDefinition ([IO.File]::ReadAllText('/src/PowerShellLambdaContext.cs')) -OutputAssembly '/out/PowerShellLambdaContext.dll'" \
 && test -f /out/PowerShellLambdaContext.dll
# lambda-entrypoint.sh and bootstrap are executed directly, so a leading UTF-8 byte order mark and
# CRLF line endings (an edit on Windows) are stripped.
COPY lambda-entrypoint.sh bootstrap /out/exec/
RUN sed -i -e '1s/^\xEF\xBB\xBF//' -e 's/\r$//' /out/exec/lambda-entrypoint.sh /out/exec/bootstrap

# 2a. The tarball image: copies only. Lay down the runtime under /var/runtime: pwsh, the
#     entrypoint, bootstrap, runtime.ps1 (the Runtime API event loop) and the helper modules.
#     Copying modules/ wholesale (incl. Private/) lets pwsh-runtime.psm1 dot-source the private
#     functions at load. Modules you add go in ./modules too, so they land in /var/runtime/modules
#     (on PSModulePath). pwsh uses the ICU libraries next to it.
FROM public.ecr.aws/lambda/provided:al2023 AS final-tarball
ARG ICU_VERSION
ENV DOTNET_SYSTEM_GLOBALIZATION_APPLOCALICU=${ICU_VERSION}
COPY --from=stage /out/powershell /var/runtime/powershell
COPY --from=stage /out/PowerShellLambdaContext.dll /var/runtime/PowerShellLambdaContext.dll
COPY PowerShellLambdaContext.cs /var/runtime/PowerShellLambdaContext.cs
COPY --from=stage --chmod=755 /out/exec/ /var/runtime/
COPY runtime.ps1               /var/runtime/runtime.ps1
COPY modules                   /var/runtime/modules

# 2b. The RPM image, linux/amd64 only. Install pwsh and relocate it out of the reserved /opt path
#     into /var/runtime, in one RUN, so the /opt copy is never kept in an image layer. pwsh leaves
#     .NET's /tmp/.dotnet behind, which is removed: Lambda reserves /tmp, so a runtime image must
#     leave it empty. The signing key is imported only when its fingerprint is the pinned one. The
#     repo file is written here, not downloaded, so its baseurl (the module's PackageRepository.Url)
#     and its package and metadata signature checks are fixed, and it names that copy of the key,
#     so dnf never fetches another. dnf resolves the system deps (libicu, openssl-libs, ...).
FROM public.ecr.aws/lambda/provided:al2023 AS final-rpm
ARG PWSH_VERSION
ARG MICROSOFT_GPG_FINGERPRINT
ARG TARGETARCH
RUN set -eu; \
    if [ "${TARGETARCH:-}" != "amd64" ]; then \
        echo "PWSH_SOURCE=rpm builds linux/amd64 only (Microsoft publishes no aarch64 RPM); build linux/arm64 with PWSH_SOURCE=tarball." >&2; exit 1; \
    fi; \
    curl -sSLf --retry __DOWNLOAD_RETRY_COUNT__ --retry-delay __DOWNLOAD_RETRY_DELAY__ --connect-timeout __DOWNLOAD_CONNECT_TIMEOUT__ --max-time __DOWNLOAD_OPERATION_TIMEOUT__ https://packages.microsoft.com/keys/microsoft.asc \
        -o /etc/pki/rpm-gpg/RPM-GPG-KEY-Microsoft; \
    fingerprints="$(gpg --show-keys --with-colons /etc/pki/rpm-gpg/RPM-GPG-KEY-Microsoft | awk -F: '$1 == "pub" { want = 1 } $1 == "fpr" && want { print $10; want = 0 }')"; \
    if [ "$fingerprints" != "$MICROSOFT_GPG_FINGERPRINT" ]; then \
        echo "The Microsoft signing key has fingerprint(s) '$fingerprints', not the pinned $MICROSOFT_GPG_FINGERPRINT; not trusting it." >&2; exit 1; \
    fi; \
    rpm --import /etc/pki/rpm-gpg/RPM-GPG-KEY-Microsoft; \
    printf '%s\n' '[packages-microsoft-com-prod]' 'name=Microsoft Production' \
        'baseurl=__PWSH_PACKAGE_REPOSITORY_URL__/' 'enabled=1' 'gpgcheck=1' \
        'repo_gpgcheck=1' 'gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-Microsoft' 'sslverify=1' \
        > /etc/yum.repos.d/microsoft.repo; \
    dnf install -y "powershell-${PWSH_VERSION}"; \
    dnf clean all; \
    mkdir -p /var/runtime/powershell; \
    cp -a /opt/microsoft/powershell/7/. /var/runtime/powershell/; \
    rm -rf /opt/microsoft /usr/bin/pwsh; \
    chmod +x /var/runtime/powershell/pwsh; \
    /var/runtime/powershell/pwsh --version; \
    rm -rf /tmp/.dotnet
# Precompiled with the in-image pwsh, so the DLL targets the exact .NET runtime that will load it.
# It comes before the files you edit, so a module change reuses it from the build cache.
COPY PowerShellLambdaContext.cs /var/runtime/PowerShellLambdaContext.cs
RUN /var/runtime/powershell/pwsh -noprofile -c \
      "Add-Type -TypeDefinition ([IO.File]::ReadAllText('/var/runtime/PowerShellLambdaContext.cs')) -OutputAssembly '/var/runtime/PowerShellLambdaContext.dll'" \
 && test -f /var/runtime/PowerShellLambdaContext.dll \
 && rm -rf /tmp/.dotnet
# Copied here, not from 'stage', so this image needs neither a tarball hash nor the host's pwsh.
COPY --chmod=755 lambda-entrypoint.sh /var/runtime/lambda-entrypoint.sh
COPY --chmod=755 bootstrap     /var/runtime/bootstrap
COPY runtime.ps1               /var/runtime/runtime.ps1
COPY modules                   /var/runtime/modules
RUN sed -i -e '1s/^\xEF\xBB\xBF//' -e 's/\r$//' /var/runtime/lambda-entrypoint.sh /var/runtime/bootstrap

# 3. Lambda runs the image's ENTRYPOINT, for a customer-managed runtime as for a function image.
#    The base image's /lambda-entrypoint.sh exits (status 142) unless it is given the handler as
#    its first argument, which a customer-managed runtime is not, so the image uses its own: it
#    takes the handler from its first argument when there is one, else from the _HANDLER Lambda
#    sets, and execs /var/runtime/bootstrap.
FROM final-${PWSH_SOURCE}
ENTRYPOINT [ "/var/runtime/lambda-entrypoint.sh" ]
