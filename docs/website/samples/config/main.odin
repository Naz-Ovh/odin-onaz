package main

import "core:fmt"
import "onaz:encoding/yaml"

Server :: struct {
	host:  string   `yaml:"host"`,
	port:  u16      `yaml:"port"`,
	hosts: []string `yaml:"allowed_hosts"`,
}

CONFIG :: `
host: 127.0.0.1
port: 8080
allowed_hosts: [onaz.naz.ovh, localhost]
`

main :: proc() {
	server: Server
	err := yaml.unmarshal_string(CONFIG, &server)
	if err.kind != .None {
		fmt.eprintln("bad config:", err)
		return
	}
	fmt.println(server.host, server.port, server.hosts)
}
