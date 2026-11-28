//go:build !windows

package main

import "errors"

func launchProfile(_, _ string) error { return errors.New("桌面配置只能在 Windows 上打开") }
