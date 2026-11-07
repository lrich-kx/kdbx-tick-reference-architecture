{{/* Pod spec for one instance row. args: root, inst. render.q has already placed $RA_HOME at raHome in every
     value (cmd, env) and named each instance's Service (svc), so the chart only lays the row out. */}}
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
{{- $waits = append $waits (printf "%s:%d" $d.svc (int $d.port)) }}
{{- end }}
{{- end -}}
restartPolicy: Always
securityContext:
  fsGroup: {{ $root.Values.fsGroup }}
{{- /* the pods share node-local volumes, so a release runs on one node: the first pod lands anywhere (or where
       nodeSelector says), the rest follow it */}}
affinity:
  podAffinity:
    requiredDuringSchedulingIgnoredDuringExecution:
      - topologyKey: kubernetes.io/hostname
        labelSelector:
          matchLabels: {"app.kubernetes.io/instance": {{ $root.Release.Name | quote }}}
{{- with $root.Values.nodeSelector }}
nodeSelector: {{ toJson . }}
{{- end }}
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
      - {{ toString . | quote }}
{{- end }}
{{- end }}
    env:
{{- /* the stack settings its files read (its `settings, from their @env), then its own env, which wins */}}
{{- $own := $i.env | default dict }}
{{- range $k := ($i.settings | default list) }}
{{- if and (hasKey $root.Values.env $k) (not (hasKey $own $k)) }}
      - name: {{ $k | quote }}
        value: {{ toString (index $root.Values.env $k) | quote }}
{{- end }}
{{- end }}
{{- range $k, $v := $own }}
      - name: {{ $k | quote }}
        value: {{ toString $v | quote }}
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
{{- range $i.dirs }}
      {{- /* a shared directory: read-write in a writer, read-only in a reader */}}
      - name: v-{{ .volume }}
        mountPath: {{ .path | quote }}
        readOnly: {{ .readOnly }}
{{- end }}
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
    {{- /* required: a pod without it waits with a clear event, rather than starting q unlicensed */}}
    secret:
      secretName: {{ $root.Values.licenseSecret | quote }}
{{- range $i.dirs }}
  - name: v-{{ .volume }}
    persistentVolumeClaim:
      claimName: {{ include "ra.claim" (dict "root" $root "volume" .volume) | quote }}
{{- end }}
{{- range $i.files }}
  - name: {{ .name }}
    configMap:
      name: {{ $root.Release.Name }}-{{ .configMap }}
      items: {{ toJson .items }}
{{- end }}
{{- end -}}

{{/* A shared directory's claim: its volumes.<name>.existingClaim, else the chart's own (data.yaml). args: root, volume */}}
{{- define "ra.claim" -}}
{{- $v := (index .root.Values.volumes .volume) | default dict -}}
{{- $v.existingClaim | default (printf "%s-%s" .root.Release.Name .volume) -}}
{{- end -}}
