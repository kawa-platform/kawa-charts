{{- define "kawa.name" -}}
{{- default "kawa" .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "kawa.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}

{{- define "kawa.gateway.fullname" -}}
{{- printf "%s-gateway" (include "kawa.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "kawa.studio.fullname" -}}
{{- printf "%s-studio" (include "kawa.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "kawa.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
app.kubernetes.io/name: {{ include "kawa.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Values.gateway.image.tag | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: kawa
{{- end }}

{{- define "kawa.gateway.selectorLabels" -}}
app.kubernetes.io/name: {{ include "kawa.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: gateway
{{- end }}

{{- define "kawa.studio.selectorLabels" -}}
app.kubernetes.io/name: {{ include "kawa.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/component: studio
{{- end }}

{{- define "kawa.gateway.secretName" -}}
{{- default (include "kawa.gateway.fullname" .) .Values.gateway.secrets.existingSecret }}
{{- end }}

{{/* The host clients reach the gateway Service on, used when advertised.host is not set. */}}
{{- define "kawa.gateway.advertisedHost" -}}
{{- printf "%s.%s.svc.cluster.local" (include "kawa.gateway.fullname" .) .Release.Namespace }}
{{- end }}

{{/* The Kafka port: the first listener in gateway.config (the gateway's default 9092). */}}
{{- define "kawa.gateway.kafkaPort" -}}
{{- $listeners := (.Values.gateway.config | default dict).listeners | default list -}}
{{- if $listeners -}}
{{- (first $listeners).port | default 9092 -}}
{{- else -}}
9092
{{- end -}}
{{- end }}

{{/* The admin port: admin.port in gateway.config (the gateway's default 8080). */}}
{{- define "kawa.gateway.adminPort" -}}
{{- ((.Values.gateway.config | default dict).admin | default dict).port | default 8080 -}}
{{- end }}

{{/* "true" when gateway.config turns the admin API on (admin.enabled; the gateway's default is off), else "". */}}
{{- define "kawa.gateway.adminEnabled" -}}
{{- if ((.Values.gateway.config | default dict).admin | default dict).enabled -}}
true
{{- end -}}
{{- end }}

{{/*
The effective metrics block: metrics in gateway.config as written, with enabled and port filled from gateway.metrics
where they are missing. No port is added when metrics are disabled. hasKey, because `default` would replace false.
*/}}
{{- define "kawa.gateway.metrics" -}}
{{- $metrics := deepCopy ((.Values.gateway.config | default dict).metrics | default dict) -}}
{{- if not (hasKey $metrics "enabled") -}}
{{- $_ := set $metrics "enabled" .Values.gateway.metrics.enabled -}}
{{- end -}}
{{- if and (ne (toString $metrics.enabled) "false") (not (hasKey $metrics "port")) -}}
{{- $_ := set $metrics "port" .Values.gateway.metrics.port -}}
{{- end -}}
{{- toYaml $metrics -}}
{{- end }}

{{/* "true" unless the effective metrics.enabled is false, else "". */}}
{{- define "kawa.gateway.metricsEnabled" -}}
{{- if ne (toString (include "kawa.gateway.metrics" . | fromYaml).enabled) "false" -}}
true
{{- end -}}
{{- end }}

{{/* The port /metrics is served on: the effective metrics.port, or the admin port without one. */}}
{{- define "kawa.gateway.metricsPort" -}}
{{- (include "kawa.gateway.metrics" . | fromYaml).port | default (include "kawa.gateway.adminPort" .) -}}
{{- end }}

{{/* "true" when metrics are enabled on a port other than the admin port, else "". */}}
{{- define "kawa.gateway.metricsSeparatePort" -}}
{{- if and (include "kawa.gateway.metricsEnabled" .) (ne (include "kawa.gateway.metricsPort" .) (include "kawa.gateway.adminPort" .)) -}}
true
{{- end -}}
{{- end }}

{{/*
The gateway's config.yaml: gateway.config as written, with the Service DNS name set as advertised.host where it is missing,
and the effective metrics block (kawa.gateway.metrics).
With a listeners list, that is the first listener's advertised.host (the internal one); other listeners are passed through.
Without one, it is the top-level advertised.host (the legacy form).
*/}}
{{- define "kawa.gateway.config" -}}
{{- $cfg := deepCopy (.Values.gateway.config | default dict) }}
{{- if $cfg.listeners }}
{{- $first := first $cfg.listeners }}
{{- $advertised := $first.advertised | default dict }}
{{- if not $advertised.host }}
{{- $_ := set $advertised "host" (include "kawa.gateway.advertisedHost" .) }}
{{- $_ := set $first "advertised" $advertised }}
{{- end }}
{{- else }}
{{- $advertised := $cfg.advertised | default dict }}
{{- if not $advertised.host }}
{{- $_ := set $advertised "host" (include "kawa.gateway.advertisedHost" .) }}
{{- end }}
{{- $_ := set $cfg "advertised" $advertised }}
{{- end }}
{{- $_ := set $cfg "metrics" (include "kawa.gateway.metrics" . | fromYaml) }}
{{- toYaml $cfg }}
{{- end }}
