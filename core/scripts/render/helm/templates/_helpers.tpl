{{/* Service name of an instance row: the resolver's `svc`, else lower-case with _ -> - */}}
{{- define "ra.svc" -}}
{{- .svc | default (.name | lower | replace "_" "-") -}}
{{- end -}}

{{/* Replace the $RA_HOME prefix in a string */}}
{{- define "ra.home" -}}
{{- .s | replace "${RA_HOME}" .root.Values.raHome | replace "$RA_HOME" .root.Values.raHome -}}
{{- end -}}

{{/* Pod spec for one instance row. args: root, inst */}}
{{- define "ra.podspec" -}}
{{- $root := .root -}}
{{- $i := .inst -}}
{{- $img := $i.image | default $root.Values.image -}}
{{- $by := dict -}}
{{- range $root.Values.instances }}{{- $_ := set $by .name . }}{{- end -}}
{{- $waits := list -}}
{{- range $a := ($i.after | default list) }}
{{- $d := get $by $a -}}
{{- if and $d $d.port }}
{{- $waits = append $waits (printf "%s:%d" (include "ra.svc" $d) (int $d.port)) }}
{{- end }}
{{- end -}}
restartPolicy: Always
securityContext:
  fsGroup: {{ $root.Values.fsGroup }}
{{- if $waits }}
initContainers:
  {{- /* start after the instances this one waits for (Compose: depends_on) */}}
  - name: wait-for-deps
    image: {{ $root.Values.image | quote }}
    imagePullPolicy: {{ $root.Values.imagePullPolicy }}
    command: ["bash", "-c", "for t in \"$@\"; do until (echo > /dev/tcp/${t%:*}/${t#*:}) 2>/dev/null; do sleep 2; done; done", "wait"{{ range $waits }}, {{ . | quote }}{{ end }}]
{{- end }}
containers:
  - name: main
    image: {{ $img | quote }}
    imagePullPolicy: {{ $root.Values.imagePullPolicy }}
    workingDir: {{ $root.Values.raHome | quote }}
{{- if $i.cmd }}
    command:
{{- range $i.cmd }}
      - {{ include "ra.home" (dict "s" (toString .) "root" $root) | quote }}
{{- end }}
{{- end }}
    env:
{{- /* the stack settings its files read (its `settings, from their @env), then its own env, which wins */}}
{{- $own := $i.env | default dict }}
{{- range $k := ($i.settings | default list) }}
{{- if and (hasKey $root.Values.env $k) (not (hasKey $own $k)) }}
      - name: {{ $k | quote }}
        value: {{ include "ra.home" (dict "s" (toString (index $root.Values.env $k)) "root" $root) | quote }}
{{- end }}
{{- end }}
{{- range $k, $v := $own }}
      - name: {{ $k | quote }}
        value: {{ include "ra.home" (dict "s" (toString $v) "root" $root) | quote }}
{{- end }}
{{- if $i.port }}
    ports:
      - name: q
        containerPort: {{ int $i.port }}
{{- if and $i.ready (eq (index $i.ready 0) "http") }}
    readinessProbe:
      httpGet:
        path: {{ index $i.ready 1 | quote }}
        port: q
{{- else if and $i.ready (eq (index $i.ready 0) "q") }}
    readinessProbe:
      exec:
        command: ["q", {{ printf "%s/core/scripts/ready.q" $root.Values.raHome | quote }}, "-port", {{ int $i.port | toString | quote }}, "-expr", {{ index $i.ready 1 | quote }}, "-q"]
      periodSeconds: 2
      timeoutSeconds: 5
      failureThreshold: 60
{{- else if and $i.ready (eq (index $i.ready 0) "cmd") }}
    readinessProbe:
      exec:
        command: ["sh", "-c", {{ index $i.ready 1 | quote }}]
      periodSeconds: 2
      timeoutSeconds: 5
      failureThreshold: 60
{{- else }}
    readinessProbe:
      tcpSocket:
        port: q
{{- end }}
{{- end }}
{{- with $i.resources }}
    resources:
{{ toYaml . | indent 6 }}
{{- end }}
    volumeMounts:
      - name: license
        mountPath: /run/secrets/kx
        readOnly: true
      - name: data
        mountPath: {{ $root.Values.dataDir | quote }}
{{- range $i.files }}
      - name: {{ .name }}
        mountPath: {{ .mountPath | quote }}
        readOnly: true
{{- with .subPath }}
        subPath: {{ . | quote }}
{{- end }}
{{- end }}
volumes:
  - name: license
    secret:
      secretName: {{ $root.Values.licenseSecret | quote }}
      optional: true
  - name: data
    persistentVolumeClaim:
      claimName: {{ include "ra.dataClaim" $root | quote }}
{{- range $i.files }}
  - name: {{ .name }}
    configMap:
      name: {{ $root.Release.Name }}-{{ .configMap }}
      items: {{ toJson .items }}
{{- end }}
{{- end -}}

{{/* The data volume's claim: an existing one (dataClaim), else the chart's own */}}
{{- define "ra.dataClaim" -}}
{{- .Values.dataClaim | default (printf "%s-data" .Release.Name) -}}
{{- end -}}
