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
{{- $q := eq ($i.kind | default "q") "q" -}}
{{- $by := dict -}}
{{- range $root.Values.instances }}{{- $_ := set $by .name . }}{{- end -}}
{{- $waits := list -}}
{{- range $a := ($i.after | default list) }}
{{- $d := get $by $a -}}
{{- if and $d (eq ($d.lifecycle | default "service") "service") $d.port }}
{{- $waits = append $waits (printf "%s:%d" (include "ra.svc" $d) (int $d.port)) }}
{{- end }}
{{- end -}}
restartPolicy: {{ if eq ($i.lifecycle | default "service") "service" }}Always{{ else }}Never{{ end }}
securityContext:
  fsGroup: {{ $root.Values.fsGroup }}
initContainers:
  {{- /* the prepare Job's marker for this revision first (Compose: service_completed_successfully), then the after deps */}}
  - name: wait-for-deps
    {{- /* the q image, which has bash: a `command role's own image need not */}}
    image: {{ $root.Values.image | quote }}
    imagePullPolicy: {{ $root.Values.imagePullPolicy }}
    env:
      - name: RA_REVISION
        value: {{ $root.Release.Revision | quote }}
    command: ["bash", "-c", "until [ \"$(cat {{ $root.Values.dataDir }}/.ra-prepared 2>/dev/null)\" = \"$RA_REVISION\" ]; do sleep 1; done; for t in \"$@\"; do until (echo > /dev/tcp/${t%:*}/${t#*:}) 2>/dev/null; do sleep 2; done; done", "wait"{{ range $waits }}, {{ . | quote }}{{ end }}]
    volumeMounts:
      - name: data
        mountPath: {{ $root.Values.dataDir | quote }}
containers:
  - name: main
    image: {{ $img | quote }}
    imagePullPolicy: {{ $root.Values.imagePullPolicy }}
{{- with $i.user }}
{{- $u := splitList ":" . }}
    securityContext:
      runAsUser: {{ index $u 0 | int64 }}
{{- if gt (len $u) 1 }}
      runAsGroup: {{ index $u 1 | int64 }}
{{- end }}
{{- end }}
{{- if $q }}
    workingDir: {{ $root.Values.raHome | quote }}
{{- end }}
{{- /* a `command role keeps its image's entrypoint, as Compose's command: does */}}
{{- if $i.cmd }}
    {{ if $q }}command{{ else }}args{{ end }}:
{{- range $i.cmd }}
      - {{ include "ra.home" (dict "s" (toString .) "root" $root) | quote }}
{{- end }}
{{- end }}
    env:
{{- range $k, $v := merge (deepCopy ($i.env | default dict)) ($root.Values.env | default dict) }}
      - name: {{ $k | quote }}
        value: {{ include "ra.home" (dict "s" (toString $v) "root" $root) | quote }}
{{- end }}
{{- if $i.port }}
    ports:
      - name: q
        containerPort: {{ int $i.port }}
{{- range $n, $p := ($i.extraPorts | default list) }}
      - name: {{ printf "x%d" $n | quote }}
        containerPort: {{ int $p }}
{{- end }}
{{- if and $i.ready (eq (index $i.ready 0) "http") }}
    readinessProbe:
      httpGet:
        path: {{ index $i.ready 1 | quote }}
        port: q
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
{{- if $q }}
    volumeMounts:
      - name: license
        mountPath: /run/secrets/kx
        readOnly: true
      - name: data
        mountPath: {{ $root.Values.dataDir | quote }}
{{- end }}
volumes:
  - name: license
    secret:
      secretName: {{ $root.Values.licenseSecret | quote }}
      optional: true
  - name: data
    persistentVolumeClaim:
      claimName: {{ include "ra.dataClaim" $root | quote }}
{{- end -}}

{{/* The data volume's claim: an existing one (dataClaim), else the chart's own */}}
{{- define "ra.dataClaim" -}}
{{- .Values.dataClaim | default (printf "%s-data" .Release.Name) -}}
{{- end -}}
