// Package market is a freelance marketplace that outsources payment safety to
// r/mwamba/vault. It never holds funds and trusts only the vault's state.
package market

import (
	"chain"
	"strconv"

	"gno.land/r/mwamba/vault"
)

type Profile struct {
	Addr      address
	Name      string
	Skills    string
	Completed int // incremented only from vault-verified completions
}

type Job struct {
	ID         uint64
	Client     address
	Title      string
	Desc       string
	Budget     int64
	Status     string // Open, Awarded, Active, Completed
	Freelancer address
	EscrowID   uint64
	Proposals  []address
}

var (
	profiles = map[address]*Profile{}
	jobs     []*Job
)

func job(id uint64) *Job {
	if id == 0 || int(id) > len(jobs) {
		panic("unknown job")
	}
	return jobs[id-1]
}

func SetProfile(cur realm, name, skills string) {
	who := cur.Previous().Address()
	if p := profiles[who]; p != nil {
		p.Name, p.Skills = name, skills
		return
	}
	profiles[who] = &Profile{Addr: who, Name: name, Skills: skills}
}

func PostJob(cur realm, title, desc string, budget int64) uint64 {
	if budget <= 0 {
		panic("budget must be positive")
	}
	j := &Job{ID: uint64(len(jobs) + 1), Client: cur.Previous().Address(), Title: title, Desc: desc, Budget: budget, Status: "Open"}
	jobs = append(jobs, j)
	return j.ID
}

func Propose(cur realm, id uint64) {
	j, who := job(id), cur.Previous().Address()
	if j.Status != "Open" || who == j.Client || profiles[who] == nil {
		panic("job closed, you are the client, or no profile")
	}
	for _, a := range j.Proposals {
		if a == who {
			panic("already proposed")
		}
	}
	j.Proposals = append(j.Proposals, who)
}

func Award(cur realm, id uint64, freelancer address) {
	j := job(id)
	if cur.Previous().Address() != j.Client || j.Status != "Open" {
		panic("only client of an open job")
	}
	for _, a := range j.Proposals {
		if a == freelancer {
			j.Freelancer, j.Status = freelancer, "Awarded"
			return
		}
	}
	panic("freelancer has not proposed")
}

// LinkEscrow: after the client creates + funds an agreement in the vault with
// ref "market:<jobID>", this verifies it on-chain and activates the job.
func LinkEscrow(cur realm, id, escrowID uint64) {
	j := job(id)
	if cur.Previous().Address() != j.Client || j.Status != "Awarded" {
		panic("only client of an awarded job")
	}
	buyer, free, total, ref, funded := vault.Summary(escrowID)
	if buyer != j.Client || free != j.Freelancer || total != j.Budget || !funded || ref != "market:"+strconv.Itoa(int(id)) {
		panic("vault agreement does not match this job (parties, budget, ref, funded)")
	}
	j.EscrowID, j.Status = escrowID, "Active"
	chain.Emit("JOB_ACTIVE", "job", strconv.Itoa(int(id)), "escrow", strconv.Itoa(int(escrowID)))
}

// Complete: anyone may call; success is read from the vault, never asserted by a user.
func Complete(cur realm, id uint64) {
	j := job(id)
	if j.Status != "Active" || !vault.AllReleased(j.EscrowID) {
		panic("job not active or escrow not settled")
	}
	j.Status = "Completed"
	profiles[j.Freelancer].Completed++
}

func Render(path string) string {
	out := "# MwambaEscrow Market\n\n"
	for _, j := range jobs {
		out += "- **#" + strconv.Itoa(int(j.ID)) + " " + j.Title + "** " + strconv.FormatInt(j.Budget, 10) + " ugnot: " + j.Status + "\n"
	}
	return out
}
