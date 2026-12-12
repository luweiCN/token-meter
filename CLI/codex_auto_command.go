package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"strconv"

	"github.com/google/uuid"
	"github.com/luweiCN/token-meter/internal/account"
)

func (s *Store) codexAutoCommand(ctx context.Context, args []string) error {
	var q autoRequest
	switch {
	case len(args) == 2 && args[0] == "identity" && args[1] == "--json":
		id, label := account.CodexAutoLogin(s.home)
		if id == "" {
			return errors.New("official Codex login required")
		}
		return printJSON(map[string]string{"executor": s.id, "account": id, "accountLabel": label})
	case len(args) == 1 && args[0] == "bind":
		return s.bindAuto(ctx, os.Stdin)
	case len(args) == 1 && args[0] == "export":
		return s.exportAuto(ctx)
	case len(args) == 2 && args[0] == "import":
		return s.importAuto(ctx, args[1], os.Stdin)
	case len(args) == 2 && args[0] == "revoke":
		return s.revokeAuto(ctx, args[1])
	case len(args) == 1 && args[0] == "leave":
		return s.leaveAuto(ctx)
	case len(args) == 1 && args[0] == "status":
		q.Action = "read"
	case len(args) == 1 && (args[0] == "on" || args[0] == "off"):
		enabled := args[0] == "on"
		q.Enabled = &enabled
	case len(args) == 2 && args[0] == "lead":
		minutes, err := strconv.Atoi(args[1])
		if err != nil || !autoLeadValid(minutes) || strconv.Itoa(minutes) != args[1] {
			return errors.New("choose 5, 10, 15, 30 or 60 minutes")
		}
		q.LeadMinutes = &minutes
	default:
		return errors.New("invalid codex-auto command; see token-meter --help")
	}

	v := s.autoResponse(ctx, "", bytes.NewReader(autoBytes(autoRequest{Action: "read"})))
	if v.Status != "ready" {
		return fmt.Errorf("Codex auto settings: %s", v.Status)
	}
	if q.Action != "read" {
		id, err := uuid.NewRandom()
		if err != nil {
			return err
		}
		q.Action, q.ChangeID, q.Account, q.Version = "set", id.String(), v.Account, v.Version
		v = s.autoResponse(ctx, "", bytes.NewReader(autoBytes(q)))
		if v.Status == "uncertain" {
			query := autoRequest{Action: "status", Account: q.Account, ChangeID: q.ChangeID}
			v = s.autoResponse(ctx, "", bytes.NewReader(autoBytes(query)))
		}
		if v.Status != "saved" || v.ChangeID != q.ChangeID {
			return fmt.Errorf("Codex auto change: %s", v.Status)
		}
	}
	fmt.Printf("%s · %s · enabled=%t · lead=%dm · enabledConfirmed=%t · leadConfirmed=%t\n",
		v.AccountLabel, v.ExecutorName, v.Enabled, v.LeadMinutes, v.EnabledConfirmed, v.LeadConfirmed)
	if !v.Enabled && !v.EnabledConfirmed {
		fmt.Printf("关闭已保存，%s 尚未确认，仍可能按原设置用卡。\n", v.ExecutorName)
	}
	return nil
}
