//go:build windows

package main

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
)

const createNewConsole = 0x00000010 // CREATE_NEW_CONSOLE

func launchProfile(product, home string) error {
	if product != "cursor" && product != "codex" {
		return fmt.Errorf("unsupported product %q", product)
	}
	if !filepath.IsAbs(home) {
		return fmt.Errorf("%s profile directory must be absolute", product)
	}
	home = filepath.Clean(home)

	var cmd *exec.Cmd
	switch product {
	case "cursor":
		cursor, err := findCursor()
		if err != nil {
			return err
		}
		data := filepath.Join(home, "UserData")
		extensions := filepath.Join(home, "Extensions")
		for _, dir := range []string{data, extensions} {
			if err := os.MkdirAll(dir, 0700); err != nil {
				return fmt.Errorf("create Cursor profile directory: %w", err)
			}
		}
		cmd = exec.Command(cursor, "--user-data-dir", data, "--extensions-dir", extensions)

	case "codex":
		cli, err := exec.LookPath("codex")
		if err != nil {
			return fmt.Errorf("find OpenAI Codex CLI on PATH: %w", err)
		}
		systemRoot := os.Getenv("SystemRoot")
		if !filepath.IsAbs(systemRoot) {
			return errors.New("cannot launch Codex CLI: SystemRoot is missing or is not absolute")
		}
		if err := os.MkdirAll(home, 0700); err != nil {
			return fmt.Errorf("create Codex CLI profile directory: %w", err)
		}

		shell := filepath.Join(systemRoot, "System32", "cmd.exe")
		cmd = exec.Command(shell)
		// cmd.exe can run both the native CLI and the npm .cmd shim.
		// Expand the path once inside quotes, with AutoRun and delayed expansion off.
		cmd.SysProcAttr = &syscall.SysProcAttr{
			CreationFlags: createNewConsole,
			CmdLine:       syscall.EscapeArg(shell) + ` /D /V:OFF /S /K "title Codex CLI & "%SWITCHER_CODEX_CLI%""`,
		}
		cmd.Env = append(os.Environ(), "CODEX_HOME="+home, "SWITCHER_CODEX_CLI="+cli)
		cmd.Env = removeCodexCredentialOverrides(cmd.Env)
	}

	if err := cmd.Start(); err != nil {
		return fmt.Errorf("start %s profile: %w", product, err)
	}
	go cmd.Wait()
	return nil
}

func findCursor() (string, error) {
	for _, path := range []struct {
		root, relative string
	}{
		{"LOCALAPPDATA", `Programs\cursor\Cursor.exe`},
		{"ProgramFiles", `cursor\Cursor.exe`},
		{"ProgramW6432", `cursor\Cursor.exe`},
		{"ProgramFiles(x86)", `cursor\Cursor.exe`},
	} {
		root := os.Getenv(path.root)
		if !filepath.IsAbs(root) {
			continue
		}
		exe := filepath.Join(root, path.relative)
		if info, err := os.Stat(exe); err == nil && info.Mode().IsRegular() {
			return exe, nil
		}
	}
	return "", errors.New("Cursor.exe was not found under LOCALAPPDATA or Program Files")
}

func removeCodexCredentialOverrides(env []string) []string {
	filtered := env[:0]
	for _, entry := range env {
		key, _, _ := strings.Cut(entry, "=")
		switch strings.ToUpper(key) {
		case "OPENAI_API_KEY", "CODEX_API_KEY", "CODEX_ACCESS_TOKEN":
			continue
		}
		filtered = append(filtered, entry)
	}
	return filtered
}
