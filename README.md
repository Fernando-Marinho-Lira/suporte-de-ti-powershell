# Suporte de TI — PowerShell

Ferramenta de suporte técnico para diagnóstico, manutenção e administração de estações Windows.

![Tela do Suporte de TI 2.2.4](tela-suporte-ti.png)

**Versão:** 2.2.4  
**Linguagem:** Windows PowerShell 5.1  
**Interface:** menu interativo em console  
**Escopo:** 37 opções no menu principal e 87 funções implementadas no script.

## Visão geral

O projeto reúne rotinas para diagnóstico de hardware e software, análise de eventos, manutenção do Windows, conectividade, gestão de usuários, segurança e recuperação.

### Funcionalidades do menu

| Área | Opções |
|---|---|
| Diagnóstico e inventário | Diagnóstico completo com relatório HTML; análise de problemas; SMART de HD/SSD; inventário de hardware e software; histórico de erros e BSOD; bateria e energia |
| Manutenção e otimização | Limpeza de temporários; otimização de desempenho; inicialização de aplicativos; reparo do Windows com DISM/SFC/CHKDSK; atualizações e drivers; reparo do Windows Update; Inicialização Rápida; aplicativos travando; verificação de malware |
| Redes e conectividade | Diagnóstico avançado; latência e perda de pacotes; DNS e portas TCP; comandos IPCONFIG; traceroute; reparo de conexão; diagnóstico de domínio/Active Directory |
| Usuários e segurança | Usuários locais; perfis; backup/restauração de arquivos; problemas de login; auditoria de segurança do Windows |
| Recuperação e ferramentas | Ponto de restauração; Restauração do Sistema; guia de recuperação de boot; Modo de Segurança; ferramentas administrativas |
| Gestão e controle | Histórico de manutenção; comparação de relatórios; exportação HTML/CSV; manutenção preventiva; desfazer otimizações |

## Arquivos

- `Suporte_de_TI_2.2.4.ps1` — script principal.
- `Suporte_de_TI_2.2.4.vbs` — inicializador via Windows Script Host, com solicitação de elevação.

Os relatórios, logs e backups de registro são gerados localmente durante a execução e não fazem parte do repositório.

## Requisitos

- Windows 10 ou Windows 11.
- Windows PowerShell 5.1.
- Conta com privilégios administrativos para as operações que exigem elevação.
- Acesso aos utilitários nativos do Windows usados pelas rotinas selecionadas.

## Como executar

1. Baixe ou clone este repositório.
2. Mantenha os dois arquivos de execução na mesma pasta.
3. Execute `Suporte_de_TI_2.2.4.vbs`.
4. Autorize a elevação pelo Controle de Conta de Usuário quando solicitada.
5. Escolha a operação desejada no menu.

Também é possível iniciar diretamente pelo PowerShell:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Suporte_de_TI_2.2.4.ps1
```

Para executar o modo automático previsto no script:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Suporte_de_TI_2.2.4.ps1 -Automatico
```

O parâmetro opcional `-PastaRelatorio` permite definir outro diretório para os relatórios:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Suporte_de_TI_2.2.4.ps1 -Automatico -PastaRelatorio "C:\TI\Relatorios"
```

## Solução de problemas

### O inicializador VBS não abre

Se o Windows bloquear a abertura do arquivo `Suporte_de_TI_2.2.4.vbs`, tente desbloqueá-lo pelo PowerShell antes de executar. Abra o PowerShell na pasta do projeto e rode:

```powershell
$arquivo = Join-Path (Get-Location) "Suporte_de_TI_2.2.4.vbs"
Unblock-File -LiteralPath $arquivo
Start-Process -FilePath $arquivo
```

Esse procedimento remove a marca de bloqueio de arquivo baixado da Internet (Mark of the Web) e inicia o VBS. Não desativa o Smart App Control nem reduz globalmente a segurança do Windows.

### Erro: caminho não encontrado

Mensagem apresentada:

```
Não é possível localizar o caminho 'C:\\windows\\system32\\CAMINHO\\Suporte_de_TI_2.2.4.ps1' porque ele não existe.
```

Isso acontece quando o texto de exemplo `CAMINHO` é executado literalmente, em vez de ser substituído pelo caminho real da pasta. Para evitar esse erro, abra o PowerShell diretamente na pasta onde estão os arquivos do projeto e use os comandos desta documentação, ou informe o caminho completo e correto do arquivo.

## Cuidados operacionais

Este utilitário executa tarefas administrativas e algumas opções podem alterar configurações do sistema, registro do Windows, rede, inicialização, perfis ou arquivos temporários.

- Leia a descrição da opção antes de confirmar uma operação.
- Faça backup dos dados importantes antes de manutenção ou recuperação.
- Em ambiente corporativo, valide as ações com a política de TI da organização.
- A exclusão de senhas ou dados de navegação pode ser permanente.
- Não execute em equipamentos de terceiros sem autorização.
- O modo automático executa um conjunto limitado de tarefas de manutenção; valide o comportamento no ambiente antes de agendar sua execução.

Consulte [docs/SEGURANCA.md](docs/SEGURANCA.md) para orientações adicionais.

## Saídas geradas

O script cria diretórios locais para logs, relatórios e backups de determinadas configurações. Esses dados podem conter informações da estação e do usuário; por isso, são excluídos do versionamento pelo `.gitignore`.

## Validação

A versão publicada foi conferida por inspeção estática do arquivo-fonte e da estrutura dos inicializadores. **Não foi executada uma bateria de testes funcionais neste ambiente.** Faça a validação em uma máquina de teste antes de utilizar em produção.

## Licença

Nenhuma licença foi atribuída a este repositório. Todos os direitos permanecem reservados ao respectivo titular até que uma licença seja escolhida.
